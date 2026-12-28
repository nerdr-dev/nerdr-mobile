// Package serve is the connector's side of the protocol the app speaks
// (docs/protocol.md): JSON lines over any stream, here standard input and
// output under SSH. It keeps a connection to the nerdr of each folder, and
// of each other machine it reaches, passes requests on and tags nerdr's
// events with their folder and machine.
package serve

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/newrepo"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/ports"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/push"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/starter"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/upload"
)

// Protocol is the version of the app's protocol; 0 while it is a draft.
const Protocol = 0

const maxLine = 4 << 20

// Config is what the connector serves.
type Config struct {
	// Version is the connector's own.
	Version string
	// Config says which folders, and how their nerdr is reached.
	follow.Config
	// Push are the devices that are notified; nil if there are none to
	// be had.
	Push *push.Devices
	// Starter starts nerdr in a folder, and lists those it could be
	// started in; nil if nerdr cannot be started.
	Starter Starter
	// Repos makes new repositories; nil if none can be made.
	Repos RepoMaker
	// Uploads keeps the files the app sends, for agents to read; nil if
	// none are taken.
	Uploads *upload.Store
	// Salt is mixed into each nerdr's key, so that two connectors give
	// the same folder different ones: the connector's, push.Salt.
	Salt string
}

// Starter starts nerdr where it does not run.
type Starter interface {
	Stopped(ctx context.Context) ([]starter.Stopped, error)
	Start(ctx context.Context, folder string) error
}

// RepoMaker makes a new repository in a folder nerdr runs in, and has
// one on GitHub.
type RepoMaker interface {
	Make(ctx context.Context, r newrepo.Request) (newrepo.Made, error)
	Publish(ctx context.Context, p newrepo.Publish) (newrepo.Published, error)
	Where(ctx context.Context, path string) (newrepo.Target, error)
}

// newRepoTime is how long making a repository may take: on GitHub too,
// and pushed there.
const newRepoTime = 90 * time.Second

// startTime is how long starting nerdr may take: the login shell asked
// for its environment, and the core started.
const startTime = 45 * time.Second

type server struct {
	cfg Config
	fo  *follow.Follower

	wmu sync.Mutex
	out io.Writer
}

type reply struct {
	ID     json.RawMessage `json:"id,omitempty"`
	Result any             `json:"result,omitempty"`
	Error  string          `json:"error,omitempty"`
}

// findTime is how long the welcome waits for nerdr to say its folders.
const findTime = 5 * time.Second

// Run serves one app over in and out until in ends.
func Run(ctx context.Context, cfg Config, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	s := &server{cfg: cfg, out: out}
	s.fo = follow.New(cfg.Config, s)
	// The welcome says the folders nerdr runs in now, if nerdr says them
	// soon; those it finds later come as folder events.
	find, cancelFind := context.WithTimeout(ctx, findTime)
	s.fo.Find(find)
	cancelFind()
	s.write(map[string]any{"protocol": Protocol, "connector": cfg.Version, "folders": s.fo.Folders()})
	s.fo.Start(ctx)
	if cfg.Uploads != nil {
		// Files not yet whole when the app goes are of no use.
		defer cfg.Uploads.Abort()
	}
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), maxLine)
	for sc.Scan() {
		if len(sc.Bytes()) > 0 {
			s.write(s.handle(sc.Bytes()))
		}
	}
	return sc.Err()
}

func (s *server) write(v any) {
	line, err := json.Marshal(v)
	if err != nil {
		return
	}
	s.wmu.Lock()
	_, _ = s.out.Write(append(line, '\n'))
	s.wmu.Unlock()
}

// folderInfo is a folder as the app is told of it: with the key its
// notifications name it by.
type folderInfo struct {
	follow.Folder
	Key string `json:"key"`
}

func (s *server) info(f follow.Folder) folderInfo {
	return folderInfo{f, push.FolderKey(s.cfg.Salt, f.Place())}
}

// Folder tells the app that a folder's nerdr was reached, or no longer is.
func (s *server) Folder(f follow.Folder, _ follow.Caller) {
	s.write(struct {
		Event string `json:"event"`
		folderInfo
	}{"folder", s.info(f)})
}

// Event passes on one of nerdr's events, with the folder it is from; one
// from another machine says its machine already.
func (s *server) Event(machine, folder string, line json.RawMessage) {
	var ev map[string]json.RawMessage
	if json.Unmarshal(line, &ev) != nil {
		return
	}
	ev["folder"], _ = json.Marshal(folder)
	if machine != "" {
		ev["machine"], _ = json.Marshal(machine)
	}
	s.write(ev)
}

// handle answers one request of the app's.
func (s *server) handle(line []byte) reply {
	var req map[string]json.RawMessage
	if err := json.Unmarshal(line, &req); err != nil {
		return reply{Error: "a request is one JSON object on a line"}
	}
	r := reply{ID: req["id"]}
	var op, folder, machine string
	_ = json.Unmarshal(req["op"], &op)
	_ = json.Unmarshal(req["folder"], &folder)
	_ = json.Unmarshal(req["machine"], &machine)
	delete(req, "id")
	delete(req, "op")
	delete(req, "folder")
	delete(req, "machine")
	if machine == "local" {
		machine = ""
	}
	switch {
	case op == "":
		r.Error = "the request has no op"
		return r
	case machine != "" && (op == "ports" || op == "stopped" || op == "start" || op == "new_repo" || op == "publish_repo" || op == "publish_where" || op == "upload"):
		r.Error = op + " is for the connector's own machine only, not " + machine
		return r
	}
	switch op {
	case "folders":
		list := []folderInfo{}
		for _, f := range s.fo.List() {
			list = append(list, s.info(f))
		}
		r.Result = list
	case "subscribe":
		r.Error = "the connector sends every folder's events without being asked"
	case "ports":
		// The servers on the machine, for the app to show through SSH.
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		ps, err := ports.List(ctx)
		cancel()
		if r.Result = ps; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	case "stopped":
		res, err := s.stopped()
		if r.Result = res; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	case "start":
		if err := s.start(folder); err != nil {
			r.Error = err.Error()
		} else {
			r.Result = struct{}{}
		}
	case "new_repo":
		res, err := s.newRepo(folder, req)
		if r.Result = res; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	case "publish_repo":
		res, err := s.publishRepo(folder, req)
		if err != nil {
			r.Error = err.Error()
		} else {
			r.Result = res
		}
	case "publish_where":
		res, err := s.publishWhere(folder, req)
		if err != nil {
			r.Error = err.Error()
		} else {
			r.Result = res
		}
	case "upload":
		res, err := s.upload(req)
		if err != nil {
			r.Error = err.Error()
		} else {
			r.Result = res
		}
	case "push_devices", "push_register", "push_set", "push_unregister":
		res, err := s.push(op, req)
		if r.Result = res; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	default:
		c, err := s.fo.Client(machine, folder)
		if err == nil {
			r.Result, err = c.Call(op, req)
		}
		if op == "quit" && errors.Is(err, nerdrapi.ErrEnded) {
			// nerdr can close before it answers a quit.
			r.Result, err = struct{}{}, nil
		}
		if err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	}
	return r
}

// stopped are the folders with saved tabs where nerdr could be started:
// with folders named, only those.
func (s *server) stopped() ([]starter.Stopped, error) {
	if s.cfg.Starter == nil {
		return []starter.Stopped{}, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	list, err := s.cfg.Starter.Stopped(ctx)
	if err != nil {
		return nil, err
	}
	out := []starter.Stopped{}
	for _, f := range list {
		if s.mayStart(f.Folder) {
			out = append(out, f)
		}
	}
	return out, nil
}

// mayStart says whether nerdr may be started in folder: any folder when
// the connector serves those nerdr runs in, else only those named.
func (s *server) mayStart(folder string) bool {
	return s.cfg.Discover != nil || s.fo.Follows(folder)
}

// start starts nerdr in folder, and follows it there: a folder event says
// when it is reached.
func (s *server) start(folder string) error {
	switch {
	case s.cfg.Starter == nil:
		return errors.New("this connector cannot start nerdr")
	case folder == "":
		return errors.New("say which folder to start nerdr in")
	case !s.mayStart(folder):
		return fmt.Errorf("the connector does not serve the folder %q", folder)
	}
	if _, err := s.fo.Client("", folder); err == nil {
		// It runs, and is reached: nothing to start.
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), startTime)
	defer cancel()
	if err := s.cfg.Starter.Start(ctx, folder); err != nil {
		return fmt.Errorf("nerdr could not be started in %s: %w", folder, err)
	}
	s.fo.Add(folder)
	return nil
}

// newRepo makes a repository in folder, where nerdr runs and is reached,
// for a tab to be made in.
func (s *server) newRepo(folder string, req map[string]json.RawMessage) (any, error) {
	if s.cfg.Repos == nil {
		return nil, errors.New("this connector cannot make repositories")
	}
	if folder == "" {
		if fs := s.fo.Folders(); len(fs) == 1 {
			folder = fs[0]
		}
	}
	if _, err := s.fo.Client("", folder); err != nil {
		return nil, err
	}
	r := newrepo.Request{Folder: folder}
	_ = json.Unmarshal(req["name"], &r.Name)
	_ = json.Unmarshal(req["github"], &r.GitHub)
	_ = json.Unmarshal(req["description"], &r.Description)
	ctx, cancel := context.WithTimeout(context.Background(), newRepoTime)
	defer cancel()
	return s.cfg.Repos.Make(ctx, r)
}

// publishRepo has a repository nerdr knows in folder, named as `repos`
// names it, on GitHub, with its base branch and a tab's branch pushed.
func (s *server) publishRepo(folder string, req map[string]json.RawMessage) (any, error) {
	if s.cfg.Repos == nil {
		return nil, errors.New("this connector cannot publish repositories")
	}
	p := newrepo.Publish{}
	_ = json.Unmarshal(req["branch"], &p.Branch)
	_ = json.Unmarshal(req["github"], &p.GitHub)
	_ = json.Unmarshal(req["description"], &p.Description)
	_ = json.Unmarshal(req["pr"], &p.PR)
	if b, ok := req["base"]; ok && (json.Unmarshal(b, &p.Base) != nil || p.Base == "") {
		// Not taken for none said, which is not checked.
		return nil, errors.New("base is the base branch publish_where said")
	}
	if to, ok := req["to"]; ok {
		// Where the app showed the push would go.
		if json.Unmarshal(to, &p.To) != nil {
			return nil, errors.New("to is the repository publish_where said, or \"\"")
		}
		p.CheckTo = true
	}
	var err error
	if p.Path, err = s.repoPath(folder, req); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), newRepoTime)
	defer cancel()
	out, err := s.cfg.Repos.Publish(ctx, p)
	if err != nil && (out.Made || len(out.Pushed) > 0) {
		// Say what was done before it failed.
		did := "made on GitHub"
		if !out.Made {
			did = "pushed " + strings.Join(out.Pushed, ", ")
		}
		err = fmt.Errorf("%s, then: %w", did, err)
	}
	return out, err
}

// publishWhere says where publish_repo would push a repository, for the
// app to show before it asks for it.
func (s *server) publishWhere(folder string, req map[string]json.RawMessage) (any, error) {
	if s.cfg.Repos == nil {
		return nil, errors.New("this connector cannot publish repositories")
	}
	path, err := s.repoPath(folder, req)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return s.cfg.Repos.Where(ctx, path)
}

// repoPath is the main checkout of the repository req names in repo, as
// nerdr's `repos` names it in folder.
func (s *server) repoPath(folder string, req map[string]json.RawMessage) (string, error) {
	c, err := s.fo.Client("", folder)
	if err != nil {
		return "", err
	}
	var name string
	_ = json.Unmarshal(req["repo"], &name)
	res, err := c.Call("repos", map[string]json.RawMessage{})
	if err != nil {
		return "", err
	}
	var repos []struct{ Name, Path string }
	_ = json.Unmarshal(res, &repos)
	for _, r := range repos {
		if r.Name == name && r.Path != "" {
			return r.Path, nil
		}
	}
	return "", fmt.Errorf("nerdr knows no repository %q here", name)
}

// upload takes a part of a file the app sends, for an agent to read.
func (s *server) upload(req map[string]json.RawMessage) (any, error) {
	if s.cfg.Uploads == nil {
		return nil, errors.New("this connector does not take files")
	}
	var id, name string
	var data *string
	var last bool
	if v, ok := req["upload"]; ok && json.Unmarshal(v, &id) != nil {
		return nil, errors.New("upload is what the answer to the first part said")
	}
	fail := func(msg string) (any, error) {
		// A part that cannot be had leaves its file of no use.
		if id != "" {
			s.cfg.Uploads.Drop(id)
		}
		return nil, errors.New(msg)
	}
	if v, ok := req["name"]; ok && json.Unmarshal(v, &name) != nil {
		return fail("name is the file's name")
	}
	if v, ok := req["last"]; ok && json.Unmarshal(v, &last) != nil {
		return fail("last is true or false")
	}
	if json.Unmarshal(req["data"], &data) != nil || data == nil {
		return fail("data is the part in base64, \"\" for none")
	}
	b, err := base64.StdEncoding.DecodeString(*data)
	if err != nil {
		return fail("data is the part in base64")
	}
	id, path, err := s.cfg.Uploads.Part(id, name, b, last)
	if err != nil {
		return nil, err
	}
	if path == "" {
		return map[string]string{"upload": id}, nil
	}
	return map[string]string{"upload": id, "path": path}, nil
}

// push answers the requests about the devices that are notified.
func (s *server) push(op string, req map[string]json.RawMessage) (any, error) {
	if s.cfg.Push == nil {
		return nil, errors.New("this connector keeps no devices to notify")
	}
	var d push.Device
	_ = json.Unmarshal(req["device"], &d.ID)
	switch op {
	case "push_register":
		_ = json.Unmarshal(req["platform"], &d.Platform)
		_ = json.Unmarshal(req["token"], &d.Token)
		_ = json.Unmarshal(req["name"], &d.Name)
		d, err := s.cfg.Push.Register(d)
		return map[string]string{"device": d.ID}, err
	case "push_set":
		var on bool
		if json.Unmarshal(req["on"], &on) != nil {
			return nil, errors.New("on is true or false")
		}
		return struct{}{}, s.cfg.Push.Set(d.ID, on)
	case "push_unregister":
		return struct{}{}, s.cfg.Push.Unregister(d.ID)
	}
	list, err := s.cfg.Push.List()
	for i := range list {
		list[i].Token = ""
	}
	if list == nil {
		list = []push.Device{}
	}
	return list, err
}
