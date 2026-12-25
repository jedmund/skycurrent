package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"
)

type ecsRegion struct {
	Label  string
	Subnet string
}

var regionalECSSubnets = []ecsRegion{
	{Label: "DoH Tokyo", Subnet: "133.242.0.0/24"},
	{Label: "DoH US West", Subnet: "54.244.0.0/24"},
	{Label: "DoH Europe", Subnet: "18.130.0.0/24"},
}

type dohResponse struct {
	Status int `json:"Status"`
	Answer []struct {
		Type int    `json:"type"`
		Data string `json:"data"`
	} `json:"Answer"`
}

func queryGoogleDoH(ctx context.Context, host string, subnet string) ([]string, error) {
	u := fmt.Sprintf("https://dns.google/resolve?name=%s&type=A", host)
	if subnet != "" {
		u += "&edns_client_subnet=" + subnet
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/dns-json")

	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	var parsed dohResponse
	if err := json.NewDecoder(resp.Body).Decode(&parsed); err != nil {
		return nil, err
	}
	var ips []string
	for _, ans := range parsed.Answer {
		if ans.Type == 1 && net.ParseIP(ans.Data) != nil {
			ips = append(ips, ans.Data)
		}
	}
	return ips, nil
}

func queryDNSServer(ctx context.Context, serverAddr string, host string) ([]string, error) {
	r := &net.Resolver{
		PreferGo: true,
		Dial: func(dialCtx context.Context, network, address string) (net.Conn, error) {
			d := net.Dialer{Timeout: 3 * time.Second}
			return d.DialContext(dialCtx, "udp", serverAddr)
		},
	}
	lookupCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()

	addrs, err := r.LookupIP(lookupCtx, "ip4", host)
	if err != nil {
		return nil, err
	}
	ips := make([]string, 0, len(addrs))
	for _, ip := range addrs {
		if v4 := ip.To4(); v4 != nil {
			ips = append(ips, v4.String())
		}
	}
	return ips, nil
}

func querySystemDNS(ctx context.Context, host string) ([]string, error) {
	lookupCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()

	addrs, err := net.DefaultResolver.LookupIP(lookupCtx, "ip4", host)
	if err != nil {
		return nil, err
	}
	ips := make([]string, 0, len(addrs))
	for _, ip := range addrs {
		if v4 := ip.To4(); v4 != nil {
			ips = append(ips, v4.String())
		}
	}
	return ips, nil
}

func discoverCandidates(ctx context.Context, pinnedIP string, customIPs []string, activeBrowserIPs []string, favoriteIPs []string) ([]Candidate, []string) {
	type discoveryHit struct {
		source    string
		ips       []string
		isCurrent bool
	}

	var mu sync.Mutex
	var hits []discoveryHit
	var wg sync.WaitGroup

	addHit := func(source string, ips []string, isCurrent bool) {
		if len(ips) == 0 {
			return
		}
		mu.Lock()
		hits = append(hits, discoveryHit{source: source, ips: ips, isCurrent: isCurrent})
		mu.Unlock()
	}

	// 1. System DNS
	wg.Add(1)
	go func() {
		defer wg.Done()
		if ips, err := querySystemDNS(ctx, TargetHost); err == nil {
			addHit("System DNS", ips, true)
		}
	}()

	// 2. Diverse public DNS resolvers (Akamai maps edge clusters per resolver)
	publicResolvers := []struct {
		label string
		addr  string
	}{
		{"Cloudflare", "1.1.1.1:53"},
		{"Google DNS", "8.8.8.8:53"},
		{"Quad9", "9.9.9.9:53"},
		{"OpenDNS", "208.67.222.222:53"},
		{"Level3", "4.2.2.1:53"},
		{"AdGuard", "94.140.14.14:53"},
		{"ControlD", "76.76.2.0:53"},
		{"Quad101", "101.101.101.101:53"},
		{"CleanBrowsing", "185.228.168.9:53"},
		{"Verisign", "64.6.64.6:53"},
	}
	for _, res := range publicResolvers {
		res := res
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ips, err := queryDNSServer(ctx, res.addr, TargetHost); err == nil {
				addHit(res.label, ips, false)
			}
		}()
	}

	// 3. Regional Akamai nodes via Google DoH ECS
	for _, region := range regionalECSSubnets {
		region := region
		wg.Add(1)
		go func() {
			defer wg.Done()
			if ips, err := queryGoogleDoH(ctx, TargetHost, region.Subnet); err == nil {
				addHit(region.Label, ips, false)
			}
		}()
	}

	wg.Wait()

	byIP := make(map[string]*Candidate)
	sourceSeen := make(map[string]map[string]bool)
	var currentIPs []string

	ensure := func(ip string) *Candidate {
		c, ok := byIP[ip]
		if !ok {
			c = &Candidate{IP: ip}
			byIP[ip] = c
			sourceSeen[ip] = make(map[string]bool)
		}
		return c
	}

	addSource := func(ip, src string) {
		if !sourceSeen[ip][src] {
			sourceSeen[ip][src] = true
			byIP[ip].Sources = append(byIP[ip].Sources, src)
		}
	}

	for _, h := range hits {
		for _, ip := range h.ips {
			c := ensure(ip)
			addSource(ip, h.source)
			if h.isCurrent {
				c.IsCurrent = true
				currentIPs = append(currentIPs, ip)
			}
		}
	}

	if pinnedIP != "" && net.ParseIP(pinnedIP) != nil {
		c := ensure(pinnedIP)
		c.IsPinned = true
		addSource(pinnedIP, "Hosts Pin")
	}

	for _, cip := range customIPs {
		cip = strings.TrimSpace(cip)
		if ip := net.ParseIP(cip); ip != nil && ip.To4() != nil {
			ensure(ip.To4().String())
			addSource(ip.To4().String(), "Custom")
		}
	}

	for _, bip := range activeBrowserIPs {
		bip = strings.TrimSpace(bip)
		if ip := net.ParseIP(bip); ip != nil && ip.To4() != nil {
			clean := ip.To4().String()
			if _, exists := byIP[clean]; !exists {
				ensure(clean)
				addSource(clean, "Active Browser")
			}
		}
	}

	for _, fip := range favoriteIPs {
		fip = strings.TrimSpace(fip)
		if ip := net.ParseIP(fip); ip != nil && ip.To4() != nil {
			clean := ip.To4().String()
			if _, exists := byIP[clean]; !exists {
				ensure(clean)
				addSource(clean, "Favorite")
			}
		}
	}

	candidates := make([]Candidate, 0, len(byIP))
	for _, c := range byIP {
		sortSources(c.Sources)
		candidates = append(candidates, *c)
	}

	sort.Slice(candidates, func(i, j int) bool {
		if candidates[i].IsCurrent != candidates[j].IsCurrent {
			return candidates[i].IsCurrent
		}
		if candidates[i].IsPinned != candidates[j].IsPinned {
			return candidates[i].IsPinned
		}
		return candidates[i].IP < candidates[j].IP
	})

	sort.Strings(currentIPs)
	currentIPs = dedupeStrings(currentIPs)
	return candidates, currentIPs
}

func sortSources(sources []string) {
	priority := func(s string) int {
		switch {
		case s == "System DNS":
			return 0
		case s == "Hosts Pin":
			return 1
		case s == "Active Browser":
			return 2
		case s == "Favorite":
			return 3
		case s == "Custom":
			return 4
		case !strings.HasPrefix(s, "DoH "):
			return 5
		default:
			return 6
		}
	}
	sort.Slice(sources, func(i, j int) bool {
		pi, pj := priority(sources[i]), priority(sources[j])
		if pi != pj {
			return pi < pj
		}
		return sources[i] < sources[j]
	})
}

func dedupeStrings(in []string) []string {
	seen := make(map[string]bool, len(in))
	out := make([]string, 0, len(in))
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}

func lookupLocations(ctx context.Context, ips []string) map[string]string {
	out := make(map[string]string)
	seen := make(map[string]bool)
	valid := make([]string, 0, len(ips))
	for _, raw := range ips {
		ip := net.ParseIP(strings.TrimSpace(raw))
		if ip == nil || ip.To4() == nil {
			continue
		}
		clean := ip.To4().String()
		if !seen[clean] {
			seen[clean] = true
			valid = append(valid, clean)
		}
	}
	if len(valid) == 0 {
		return out
	}

	reqCtx, cancel := context.WithTimeout(ctx, 4500*time.Millisecond)
	defer cancel()

	url := "https://get.geojs.io/v1/ip/geo.json?ip=" + strings.Join(valid, ",")
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, url, nil)
	if err != nil {
		return out
	}
	req.Header.Set("User-Agent", "SkyCurrent/1.0")

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return out
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return out
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, 256*1024))
	if err != nil {
		return out
	}

	type geoEntry struct {
		IP          string `json:"ip"`
		City        string `json:"city"`
		Region      string `json:"region"`
		CountryCode string `json:"country_code"`
		Country     string `json:"country"`
	}

	var entries []geoEntry
	if err := json.Unmarshal(body, &entries); err != nil {
		var single geoEntry
		if err2 := json.Unmarshal(body, &single); err2 == nil && single.IP != "" {
			entries = []geoEntry{single}
		} else {
			return out
		}
	}

	for _, e := range entries {
		if e.IP == "" {
			continue
		}
		city := strings.TrimSpace(e.City)
		region := strings.TrimSpace(e.Region)
		cc := strings.TrimSpace(e.CountryCode)
		country := strings.TrimSpace(e.Country)

		var label string
		switch {
		case city != "" && cc != "":
			label = city + ", " + cc
		case region != "" && cc != "":
			label = region + ", " + cc
		case city != "":
			label = city
		case country != "":
			label = country
		}
		if label != "" {
			out[e.IP] = label
		}
	}
	return out
}
