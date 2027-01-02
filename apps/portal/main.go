package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"html/template"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	saTokenPath    = "/var/run/secrets/kubernetes.io/serviceaccount/token"
	saCAPath       = "/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
	svidPath       = "/svid/svid.0.pem"
	defaultAPIBase = "https://kubernetes.default.svc"
	maxBodyBytes   = 10 << 20
)

func apiBaseURL() string {
	host := os.Getenv("KUBERNETES_SERVICE_HOST")
	port := os.Getenv("KUBERNETES_SERVICE_PORT")
	if host != "" && port != "" {
		if strings.Contains(host, ":") {
			return fmt.Sprintf("https://[%s]:%s", host, port)
		}
		return fmt.Sprintf("https://%s:%s", host, port)
	}
	return defaultAPIBase
}

func sanitizeScheme(s string) string {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "http", "https":
		return strings.ToLower(strings.TrimSpace(s))
	default:
		return ""
	}
}

type httpRouteList struct {
	Items []httpRoute `json:"items"`
}

type httpRoute struct {
	Metadata struct {
		Name        string            `json:"name"`
		Namespace   string            `json:"namespace"`
		Annotations map[string]string `json:"annotations"`
	} `json:"metadata"`
	Spec struct {
		Hostnames  []string `json:"hostnames"`
		ParentRefs []struct {
			Name        string `json:"name"`
			SectionName string `json:"sectionName"`
		} `json:"parentRefs"`
		Rules []struct {
			BackendRefs []struct {
				Name      string `json:"name"`
				Namespace string `json:"namespace"`
			} `json:"backendRefs"`
			Matches []struct {
				Path struct {
					Value string `json:"value"`
				} `json:"path"`
			} `json:"matches"`
		} `json:"rules"`
	} `json:"spec"`
}

type endpointSliceList struct {
	Items []struct {
		Metadata struct {
			Namespace string            `json:"namespace"`
			Labels    map[string]string `json:"labels"`
		} `json:"metadata"`
		Endpoints []struct {
			Conditions struct {
				Ready *bool `json:"ready"`
			} `json:"conditions"`
		} `json:"endpoints"`
	} `json:"items"`
}

type policyReportList struct {
	Items []struct {
		Metadata struct {
			Namespace string `json:"namespace"`
		} `json:"metadata"`
		Summary struct {
			Pass  int `json:"pass"`
			Fail  int `json:"fail"`
			Warn  int `json:"warn"`
			Error int `json:"error"`
		} `json:"summary"`
	} `json:"items"`
}

type policySummary struct {
	Pass int `json:"pass"`
	Fail int `json:"fail"`
}

type routeCard struct {
	Title     string `json:"title"`
	Namespace string `json:"namespace"`
	Name      string `json:"name"`
	URL       string `json:"url"`
	Host      string `json:"host"`
	Path      string `json:"path"`
	Gateway   string `json:"gateway"`
	Health    string `json:"health"`
	PolPass   int    `json:"policy_pass"`
	PolFail   int    `json:"policy_fail"`
}

type pageData struct {
	Routes         []routeCard
	NodeName       string
	PodName        string
	PodNamespace   string
	PodIP          string
	ServiceAccount string
	SpiffeID       string
	UpdatedAt      string
	Error          string
}

type server struct {
	client   *http.Client
	vmClient *http.Client
	vmURL    string
	apiBase  string
}

type topoEdge struct {
	Source  string  `json:"source"`
	Target  string  `json:"target"`
	Kind    string  `json:"kind"`
	Rate    float64 `json:"rate"`
	Dropped bool    `json:"dropped"`
}

type topoGraph struct {
	Nodes     []string   `json:"nodes"`
	Edges     []topoEdge `json:"edges"`
	Source    string     `json:"source"`
	UpdatedAt string     `json:"updated_at"`
}

type promResp struct {
	Status string `json:"status"`
	Data   struct {
		Result []struct {
			Metric map[string]string `json:"metric"`
			Value  []any             `json:"value"`
		} `json:"result"`
	} `json:"data"`
}

func (s *server) vmQuery(ctx context.Context, expr string) ([]struct {
	Metric map[string]string `json:"metric"`
	Value  []any             `json:"value"`
}, error) {
	u := strings.TrimRight(s.vmURL, "/") + "/api/v1/query?query=" + url.QueryEscape(expr)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	resp, err := s.vmClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("vm returned %s", resp.Status)
	}
	var out promResp
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxBodyBytes)).Decode(&out); err != nil {
		return nil, err
	}
	if out.Status != "" && out.Status != "success" {
		return nil, fmt.Errorf("vm query status %q", out.Status)
	}
	return out.Data.Result, nil
}

func parsePromVal(v []any) float64 {
	if len(v) < 2 {
		return 0
	}
	s, ok := v[1].(string)
	if !ok {
		return 0
	}
	f, _ := strconv.ParseFloat(s, 64)
	return f
}

func (s *server) buildTopology(ctx context.Context, r *http.Request) topoGraph {
	g := topoGraph{
		Nodes:     []string{},
		Edges:     []topoEdge{},
		UpdatedAt: time.Now().UTC().Format("15:04:05 UTC"),
	}
	nodeSet := map[string]bool{}
	edgeSeen := map[string]bool{}
	addEdge := func(src, dst, kind string, rate float64, dropped bool) {
		if src == "" || dst == "" || src == dst {
			return
		}
		key := src + "\x00" + dst + "\x00" + kind
		if edgeSeen[key] {
			return
		}
		edgeSeen[key] = true
		nodeSet[src] = true
		nodeSet[dst] = true
		g.Edges = append(g.Edges, topoEdge{
			Source:  src,
			Target:  dst,
			Kind:    kind,
			Rate:    rate,
			Dropped: dropped,
		})
	}

	if s.vmURL != "" {
		rows, err := s.vmQuery(ctx, `sum by (source, destination) (rate(hubble_http_requests_total[1h])) > 0`)
		if err != nil {
			log.Printf("topology vm query error: %v", err)
		} else if len(rows) > 0 {
			for _, row := range rows {
				addEdge(row.Metric["source"], row.Metric["destination"], "http", parsePromVal(row.Value), false)
			}
			g.Source = "hubble-http"
		}
	}

	if len(g.Edges) == 0 {
		routes, err := s.listRoutes(ctx, r)
		if err != nil {
			log.Printf("topology fallback listRoutes error: %v", err)
		} else {
			for _, rt := range routes {
				gw := rt.Gateway
				if gw == "" {
					gw = "gateway"
				}
				addEdge(gw, rt.Namespace, "route", 1, false)
			}
			g.Source = "httproutes"
		}
	}

	for n := range nodeSet {
		g.Nodes = append(g.Nodes, n)
	}
	sort.Strings(g.Nodes)
	sort.Slice(g.Edges, func(i, j int) bool {
		if g.Edges[i].Source != g.Edges[j].Source {
			return g.Edges[i].Source < g.Edges[j].Source
		}
		return g.Edges[i].Target < g.Edges[j].Target
	})
	return g
}

func newK8sClient() (*http.Client, error) {
	caPEM, err := os.ReadFile(saCAPath)
	if err != nil {
		return nil, fmt.Errorf("read CA: %w", err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(caPEM) {
		return nil, fmt.Errorf("failed to parse CA bundle")
	}
	return &http.Client{
		Timeout: 5 * time.Second,
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{
				RootCAs:    pool,
				MinVersion: tls.VersionTLS12,
			},
		},
	}, nil
}

func readSpiffeID() string {
	data, err := os.ReadFile(svidPath)
	if err != nil {
		return ""
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return ""
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return ""
	}
	for _, u := range cert.URIs {
		if u.Scheme == "spiffe" {
			return u.String()
		}
	}
	return ""
}

func (s *server) k8sGet(ctx context.Context, path string, out any) error {
	tokenBytes, err := os.ReadFile(saTokenPath)
	if err != nil {
		return fmt.Errorf("read SA token: %w", err)
	}
	base := s.apiBase
	if base == "" {
		base = defaultAPIBase
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(tokenBytes)))

	resp, err := s.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("kubernetes API %s returned %s", path, resp.Status)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, maxBodyBytes)).Decode(out)
}

func (s *server) healthByService(ctx context.Context) map[string]string {
	type counts struct{ total, ready int }
	bySvc := map[string]counts{}
	var list endpointSliceList
	if err := s.k8sGet(ctx, "/apis/discovery.k8s.io/v1/endpointslices", &list); err != nil {
		log.Printf("endpointslices list error: %v", err)
		return map[string]string{}
	}
	for _, es := range list.Items {
		svc := es.Metadata.Labels["kubernetes.io/service-name"]
		if svc == "" {
			continue
		}
		key := es.Metadata.Namespace + "/" + svc
		c := bySvc[key]
		for _, ep := range es.Endpoints {
			c.total++
			if ep.Conditions.Ready != nil && *ep.Conditions.Ready {
				c.ready++
			}
		}
		bySvc[key] = c
	}
	res := make(map[string]string, len(bySvc))
	for k, c := range bySvc {
		res[k] = classifyHealth(c.total, c.ready)
	}
	return res
}

func firstBackendRef(rt httpRoute) (ns, name string) {
	ns = rt.Metadata.Namespace
	for _, rule := range rt.Spec.Rules {
		if len(rule.BackendRefs) > 0 && rule.BackendRefs[0].Name != "" {
			if rule.BackendRefs[0].Namespace != "" {
				ns = rule.BackendRefs[0].Namespace
			}
			return ns, rule.BackendRefs[0].Name
		}
	}
	return ns, ""
}

func classifyHealth(total, ready int) string {
	switch {
	case total == 0 || ready == 0:
		return "down"
	case ready < total:
		return "degraded"
	default:
		return "ready"
	}
}

func (s *server) policyByNamespace(ctx context.Context) map[string]policySummary {
	res := map[string]policySummary{}
	var list policyReportList
	if err := s.k8sGet(ctx, "/apis/wgpolicyk8s.io/v1alpha2/policyreports", &list); err != nil {
		log.Printf("policyreports list error: %v", err)
		return res
	}
	for _, pr := range list.Items {
		ns := pr.Metadata.Namespace
		cur := res[ns]
		cur.Pass += pr.Summary.Pass
		cur.Fail += pr.Summary.Fail + pr.Summary.Error
		res[ns] = cur
	}
	return res
}

func (s *server) listRoutes(ctx context.Context, r *http.Request) ([]routeCard, error) {
	var list httpRouteList
	if err := s.k8sGet(ctx, "/apis/gateway.networking.k8s.io/v1/httproutes", &list); err != nil {
		return nil, err
	}
	policies := s.policyByNamespace(ctx)
	healthMap := s.healthByService(ctx)

	reqHost := r.Host
	reqScheme := "http"
	xfp := strings.ToLower(strings.TrimSpace(strings.Split(r.Header.Get("X-Forwarded-Proto"), ",")[0]))
	if xfp == "https" || r.TLS != nil {
		reqScheme = "https"
	}

	var cards []routeCard
	for _, rt := range list.Items {
		if strings.EqualFold(rt.Metadata.Annotations["portal.nhlabs.org/hidden"], "true") {
			continue
		}
		title := rt.Metadata.Annotations["portal.nhlabs.org/title"]
		if title == "" {
			title = rt.Metadata.Name
		}

		path := "/"
		if len(rt.Spec.Rules) > 0 && len(rt.Spec.Rules[0].Matches) > 0 && rt.Spec.Rules[0].Matches[0].Path.Value != "" {
			path = rt.Spec.Rules[0].Matches[0].Path.Value
		}
		svcNS, svcName := firstBackendRef(rt)

		health := "unknown"
		if svcNS != "" && svcName != "" {
			if h, ok := healthMap[svcNS+"/"+svcName]; ok {
				health = h
			} else if len(healthMap) > 0 {
				health = "down"
			}
		}
		ps := policies[rt.Metadata.Namespace]

		gateway := ""
		scheme := sanitizeScheme(rt.Metadata.Annotations["portal.nhlabs.org/scheme"])
		if len(rt.Spec.ParentRefs) > 0 {
			gateway = rt.Spec.ParentRefs[0].Name
			if scheme == "" {
				scheme = sanitizeScheme(rt.Spec.ParentRefs[0].SectionName)
			}
		}
		if scheme == "" {
			scheme = reqScheme
		}

		hostnames := rt.Spec.Hostnames
		if len(hostnames) == 0 {
			hostnames = []string{reqHost}
		}
		for _, h := range hostnames {
			urlStr := fmt.Sprintf("%s://%s%s", scheme, h, path)
			cards = append(cards, routeCard{
				Title:     title,
				Namespace: rt.Metadata.Namespace,
				Name:      rt.Metadata.Name,
				URL:       urlStr,
				Host:      h,
				Path:      path,
				Gateway:   gateway,
				Health:    health,
				PolPass:   ps.Pass,
				PolFail:   ps.Fail,
			})
		}
	}

	sort.Slice(cards, func(i, j int) bool {
		if cards[i].Namespace != cards[j].Namespace {
			return cards[i].Namespace < cards[j].Namespace
		}
		if cards[i].Title != cards[j].Title {
			return cards[i].Title < cards[j].Title
		}
		return cards[i].URL < cards[j].URL
	})
	return cards, nil
}

var pageTmpl = template.Must(template.New("index").Parse(`<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>Cluster Portal</title>
  <style>
    :root { color-scheme: dark; font-family: ui-sans-serif, system-ui, -apple-system, sans-serif; }
    * { box-sizing: border-box; }
    body { max-width: 860px; margin: 3rem auto; padding: 0 1.25rem; line-height: 1.5; background: #0d1117; color: #e6edf3; }
    header { display: flex; justify-content: space-between; align-items: baseline; flex-wrap: wrap; gap: 0.5rem; }
    h1 { font-size: 1.5rem; margin: 0; letter-spacing: -0.02em; }
    .api { font-size: 0.8rem; color: #58a6ff; text-decoration: none; }
    .api:hover { text-decoration: underline; }
    .sub { color: #8b949e; font-size: 0.875rem; margin: 0.35rem 0 1.75rem; }
    .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(250px, 1fr)); gap: 0.85rem; }
    a.card { display: block; padding: 1rem 1.1rem; background: #161b22; border: 1px solid #30363d; border-radius: 10px; text-decoration: none; color: inherit; transition: border-color 0.15s ease, transform 0.15s ease, background 0.15s ease; }
    a.card:hover { border-color: #58a6ff; background: #1c222b; transform: translateY(-1px); }
    .card-top { display: flex; align-items: center; justify-content: space-between; gap: 0.5rem; }
    .title { font-weight: 600; font-size: 1rem; color: #f0f6fc; display: flex; align-items: center; gap: 0.45rem; }
    .dot { width: 8px; height: 8px; border-radius: 50%; flex-shrink: 0; }
    .dot.ready { background: #3fb950; box-shadow: 0 0 6px rgba(63,185,80,0.6); }
    .dot.degraded { background: #d29922; box-shadow: 0 0 6px rgba(210,153,34,0.6); }
    .dot.down { background: #f85149; box-shadow: 0 0 6px rgba(248,81,73,0.6); }
    .dot.unknown { background: #6e7681; }
    .badges { display: flex; flex-wrap: wrap; gap: 0.35rem; margin-top: 0.4rem; }
    .badge { display: inline-block; padding: 0.1rem 0.45rem; font-size: 0.72rem; border-radius: 999px; background: #21262d; color: #79c0ff; border: 1px solid #30363d; }
    .badge.ok { color: #3fb950; border-color: rgba(63,185,80,0.4); }
    .badge.fail { color: #f85149; border-color: rgba(248,81,73,0.4); }
    .url { font-size: 0.78rem; color: #8b949e; margin-top: 0.5rem; word-break: break-all; }
    .err { padding: 0.75rem 1rem; background: #2d1214; border: 1px solid #f85149; color: #ffa198; border-radius: 8px; margin-bottom: 1rem; }
    footer { margin-top: 2.5rem; padding-top: 1rem; border-top: 1px solid #21262d; font-size: 0.78rem; color: #8b949e; display: flex; flex-direction: column; gap: 0.25rem; }
    code { font-family: ui-monospace, SFMono-Regular, monospace; font-size: 0.82em; color: #c9d1d9; }
  </style>
</head>
<body>
  <header>
    <h1>Cluster Portal</h1>
    <a class="api" href="/api/routes"><code>/api/routes</code></a> &middot;
    <a class="api" href="/api/topology"><code>/api/topology</code></a>
  </header>
  <div class="sub">Live <code>HTTPRoute</code> discovery &middot; {{len .Routes}} service(s) &middot; {{.UpdatedAt}}</div>
  {{if .Error}}<div class="err">{{.Error}}</div>{{end}}
  <div class="grid">
    {{range .Routes}}
      <a class="card" href="{{.URL}}" target="_blank" rel="noopener">
        <div class="card-top">
          <div class="title"><span class="dot {{.Health}}" title="Backend: {{.Health}}"></span>{{.Title}}</div>
        </div>
        <div class="badges">
          <span class="badge">{{.Namespace}}/{{.Name}}</span>
          {{if gt .PolFail 0}}<span class="badge fail">{{.PolFail}} fail</span>{{else if gt .PolPass 0}}<span class="badge ok">{{.PolPass}} pass</span>{{end}}
        </div>
        <div class="url">{{.URL}}</div>
      </a>
    {{else}}
      <p style="color:#8b949e;">No HTTPRoutes discovered yet.</p>
    {{end}}
  </div>
  <h2 style="font-size:1rem;margin:2rem 0 0.6rem;">Service Topology <span id="topo-src" class="badge" style="margin-left:0.4rem;"></span></h2>
  <div style="background:#161b22;border:1px solid #30363d;border-radius:10px;padding:0.75rem;">
    <svg id="topo" viewBox="0 0 780 340" style="width:100%;height:auto;display:block;"></svg>
  </div>
  <script>
    fetch('/api/topology').then(r => r.json()).then(g => {
      const svg = document.getElementById('topo');
      const src = document.getElementById('topo-src');
      src.textContent = g.source || 'empty';
      if (!g.nodes || g.nodes.length === 0) return;
      const cx = 390, cy = 170, rx = 270, ry = 120;
      const pos = {};
      g.nodes.forEach((n, i) => {
        const a = (2 * Math.PI * i) / g.nodes.length - Math.PI / 2;
        pos[n] = { x: cx + rx * Math.cos(a), y: cy + ry * Math.sin(a) };
      });
      const mk = (tag, attrs) => {
        const el = document.createElementNS('http://www.w3.org/2000/svg', tag);
        Object.entries(attrs).forEach(([k, v]) => el.setAttribute(k, v));
        return el;
      };
      const defs = mk('defs', {});
      [['arr-ok', '#58a6ff'], ['arr-drop', '#f85149']].forEach(([id, c]) => {
        const m = mk('marker', { id, viewBox: '0 0 10 10', refX: '10', refY: '5', markerWidth: '6', markerHeight: '6', orient: 'auto-start-reverse' });
        m.appendChild(mk('path', { d: 'M 0 0 L 10 5 L 0 10 z', fill: c }));
        defs.appendChild(m);
      });
      svg.appendChild(defs);
      (g.edges || []).forEach(e => {
        const s = pos[e.source], t = pos[e.target];
        if (!s || !t) return;
        const attrs = { x1: s.x, y1: s.y, x2: t.x, y2: t.y, stroke: e.dropped ? '#f85149' : '#58a6ff', 'stroke-width': e.dropped ? '2' : '1.5', 'stroke-opacity': '0.8', 'marker-end': e.dropped ? 'url(#arr-drop)' : 'url(#arr-ok)' };
        if (e.dropped) attrs['stroke-dasharray'] = '5 4';
        svg.appendChild(mk('line', attrs));
      });
      g.nodes.forEach(n => {
        const p = pos[n];
        const gr = mk('g', {});
        gr.appendChild(mk('rect', { x: p.x - 62, y: p.y - 14, width: 124, height: 28, rx: 6, fill: '#21262d', stroke: '#30363d' }));
        const tx = mk('text', { x: p.x, y: p.y + 4, 'text-anchor': 'middle', fill: '#e6edf3', 'font-size': '11', 'font-family': 'ui-monospace,SFMono-Regular,monospace' });
        tx.textContent = n;
        gr.appendChild(tx);
        svg.appendChild(gr);
      });
    }).catch(() => {});
  </script>
  <footer>
    <div>
      node <code>{{.NodeName}}</code> &middot;
      pod <code>{{.PodNamespace}}/{{.PodName}}</code> (<code>{{.PodIP}}</code>) &middot;
      sa <code>{{.ServiceAccount}}</code>
    </div>
    {{if .SpiffeID}}<div>spiffe <code>{{.SpiffeID}}</code></div>{{end}}
  </footer>
</body>
</html>
`))

func withSecurityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		next.ServeHTTP(w, r)
	})
}

func main() {
	client, err := newK8sClient()
	if err != nil {
		log.Fatalf("init kubernetes client: %v", err)
	}
	vmURL := os.Getenv("VM_URL")
	s := &server{
		client:   client,
		vmClient: &http.Client{Timeout: 3 * time.Second},
		vmURL:    vmURL,
		apiBase:  apiBaseURL(),
	}
	spiffeID := readSpiffeID()

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	mux.HandleFunc("GET /api/topology", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if err := json.NewEncoder(w).Encode(s.buildTopology(r.Context(), r)); err != nil {
			log.Printf("encode topology: %v", err)
		}
	})
	mux.HandleFunc("GET /api/routes", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		routes, err := s.listRoutes(r.Context(), r)
		if err != nil {
			w.WriteHeader(http.StatusBadGateway)
			_ = json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
			return
		}
		if err := json.NewEncoder(w).Encode(routes); err != nil {
			log.Printf("encode routes: %v", err)
		}
	})
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		data := pageData{
			NodeName:       os.Getenv("NODE_NAME"),
			PodName:        os.Getenv("POD_NAME"),
			PodNamespace:   os.Getenv("POD_NAMESPACE"),
			PodIP:          os.Getenv("POD_IP"),
			ServiceAccount: os.Getenv("POD_SERVICE_ACCOUNT"),
			SpiffeID:       spiffeID,
			UpdatedAt:      time.Now().UTC().Format("15:04:05 UTC"),
		}
		status := http.StatusOK
		routes, err := s.listRoutes(r.Context(), r)
		if err != nil {
			data.Error = err.Error()
			status = http.StatusBadGateway
		} else {
			data.Routes = routes
		}
		var buf bytes.Buffer
		if err := pageTmpl.Execute(&buf, data); err != nil {
			log.Printf("render index template: %v", err)
			http.Error(w, "render error", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(status)
		_, _ = buf.WriteTo(w)
	})

	addr := ":8080"
	if v := os.Getenv("LISTEN_ADDR"); v != "" {
		addr = v
	}
	httpSrv := &http.Server{
		Addr:              addr,
		Handler:           withSecurityHeaders(mux),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      15 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    1 << 20,
	}

	go func() {
		log.Printf("portal listening on %s (spiffe=%q)", addr, spiffeID)
		if err := httpSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("listen: %v", err)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := httpSrv.Shutdown(ctx); err != nil {
		log.Printf("http shutdown: %v", err)
	}
}
