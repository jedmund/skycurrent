export namespace main {
	
	export class BrowserInfo {
	    id: string;
	    name: string;
	    path: string;
	    iconDataUrl?: string;
	
	    static createFrom(source: any = {}) {
	        return new BrowserInfo(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.id = source["id"];
	        this.name = source["name"];
	        this.path = source["path"];
	        this.iconDataUrl = source["iconDataUrl"];
	    }
	}
	export class ActiveBrowserRoute {
	    browser: BrowserInfo;
	    ip: string;
	    launchedAt: string;
	
	    static createFrom(source: any = {}) {
	        return new ActiveBrowserRoute(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.browser = this.convertValues(source["browser"], BrowserInfo);
	        this.ip = source["ip"];
	        this.launchedAt = source["launchedAt"];
	    }
	
		convertValues(a: any, classs: any, asMap: boolean = false): any {
		    if (!a) {
		        return a;
		    }
		    if (a.slice && a.map) {
		        return (a as any[]).map(elem => this.convertValues(elem, classs));
		    } else if ("object" === typeof a) {
		        if (asMap) {
		            for (const key of Object.keys(a)) {
		                a[key] = new classs(a[key]);
		            }
		            return a;
		        }
		        return new classs(a);
		    }
		    return a;
		}
	}
	export class BaselineResult {
	    host: string;
	    ip: string;
	    tcpMs: number;
	    ttfbMs: number;
	    error?: string;
	
	    static createFrom(source: any = {}) {
	        return new BaselineResult(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.host = source["host"];
	        this.ip = source["ip"];
	        this.tcpMs = source["tcpMs"];
	        this.ttfbMs = source["ttfbMs"];
	        this.error = source["error"];
	    }
	}
	
	export class RouteHealthAlert {
	    ip: string;
	    severity: string;
	    pillText: string;
	    message: string;
	    isHostsPin: boolean;
	
	    static createFrom(source: any = {}) {
	        return new RouteHealthAlert(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.ip = source["ip"];
	        this.severity = source["severity"];
	        this.pillText = source["pillText"];
	        this.message = source["message"];
	        this.isHostsPin = source["isHostsPin"];
	    }
	}
	export class EnvironmentInfo {
	    platform: string;
	    desktopEnv: string;
	    appVersion: string;
	    appBuild: string;
	    targetHost: string;
	    baselineHost: string;
	    pinnedIp: string;
	    pinnedAt: string;
	    hostsPath: string;
	    browsers: BrowserInfo[];
	    defaultBrowserId: string;
	    customIps: string[];
	    favoriteIps: string[];
	    autoRefreshSeconds: number;
	    hideFlagBanner: boolean;
	    launchAtLogin: boolean;
	    accentColor: string;
	    activeRoutes: ActiveBrowserRoute[];
	    routeAlert?: RouteHealthAlert;
	    supportsMica: boolean;
	
	    static createFrom(source: any = {}) {
	        return new EnvironmentInfo(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.platform = source["platform"];
	        this.desktopEnv = source["desktopEnv"];
	        this.appVersion = source["appVersion"];
	        this.appBuild = source["appBuild"];
	        this.targetHost = source["targetHost"];
	        this.baselineHost = source["baselineHost"];
	        this.pinnedIp = source["pinnedIp"];
	        this.pinnedAt = source["pinnedAt"];
	        this.hostsPath = source["hostsPath"];
	        this.browsers = this.convertValues(source["browsers"], BrowserInfo);
	        this.defaultBrowserId = source["defaultBrowserId"];
	        this.customIps = source["customIps"];
	        this.favoriteIps = source["favoriteIps"];
	        this.autoRefreshSeconds = source["autoRefreshSeconds"];
	        this.hideFlagBanner = source["hideFlagBanner"];
	        this.launchAtLogin = source["launchAtLogin"];
	        this.accentColor = source["accentColor"];
	        this.activeRoutes = this.convertValues(source["activeRoutes"], ActiveBrowserRoute);
	        this.routeAlert = this.convertValues(source["routeAlert"], RouteHealthAlert);
	        this.supportsMica = source["supportsMica"];
	    }
	
		convertValues(a: any, classs: any, asMap: boolean = false): any {
		    if (!a) {
		        return a;
		    }
		    if (a.slice && a.map) {
		        return (a as any[]).map(elem => this.convertValues(elem, classs));
		    } else if ("object" === typeof a) {
		        if (asMap) {
		            for (const key of Object.keys(a)) {
		                a[key] = new classs(a[key]);
		            }
		            return a;
		        }
		        return new classs(a);
		    }
		    return a;
		}
	}
	export class ProbeResult {
	    ip: string;
	    sources: string[];
	    isCurrent: boolean;
	    isPinned: boolean;
	    location?: string;
	    edgePingMs: number;
	    tlsMs: number;
	    originTtfbMs: number;
	    minTtfbMs: number;
	    maxTtfbMs: number;
	    jitterMs: number;
	    deltaVsBaselineMs: number;
	    originVerified: boolean;
	    statusCode: number;
	    akamaiGrn: string;
	    samples: number[];
	    error?: string;
	
	    static createFrom(source: any = {}) {
	        return new ProbeResult(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.ip = source["ip"];
	        this.sources = source["sources"];
	        this.isCurrent = source["isCurrent"];
	        this.isPinned = source["isPinned"];
	        this.location = source["location"];
	        this.edgePingMs = source["edgePingMs"];
	        this.tlsMs = source["tlsMs"];
	        this.originTtfbMs = source["originTtfbMs"];
	        this.minTtfbMs = source["minTtfbMs"];
	        this.maxTtfbMs = source["maxTtfbMs"];
	        this.jitterMs = source["jitterMs"];
	        this.deltaVsBaselineMs = source["deltaVsBaselineMs"];
	        this.originVerified = source["originVerified"];
	        this.statusCode = source["statusCode"];
	        this.akamaiGrn = source["akamaiGrn"];
	        this.samples = source["samples"];
	        this.error = source["error"];
	    }
	}
	
	export class ScanSummary {
	    baseline: BaselineResult;
	    currentIps: string[];
	    pinnedIp: string;
	    results: ProbeResult[];
	    scannedAt: string;
	
	    static createFrom(source: any = {}) {
	        return new ScanSummary(source);
	    }
	
	    constructor(source: any = {}) {
	        if ('string' === typeof source) source = JSON.parse(source);
	        this.baseline = this.convertValues(source["baseline"], BaselineResult);
	        this.currentIps = source["currentIps"];
	        this.pinnedIp = source["pinnedIp"];
	        this.results = this.convertValues(source["results"], ProbeResult);
	        this.scannedAt = source["scannedAt"];
	    }
	
		convertValues(a: any, classs: any, asMap: boolean = false): any {
		    if (!a) {
		        return a;
		    }
		    if (a.slice && a.map) {
		        return (a as any[]).map(elem => this.convertValues(elem, classs));
		    } else if ("object" === typeof a) {
		        if (asMap) {
		            for (const key of Object.keys(a)) {
		                a[key] = new classs(a[key]);
		            }
		            return a;
		        }
		        return new classs(a);
		    }
		    return a;
		}
	}

}

