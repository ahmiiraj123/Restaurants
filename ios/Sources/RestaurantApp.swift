import UIKit
import SwiftUI
import VisionKit
import Security
import AVFoundation
import CoreImage
import PDFKit
import AudioToolbox
import PhotosUI
import UserNotifications

typealias JSON = [String: Any]
struct Row: Identifiable {
    let raw: JSON
    var id: String { !s("user_id").isEmpty ? s("user_id") : s("id").isEmpty ? s("menu_item_id") + ":" + s("guest_token") + ":" + s("purchaser_name") : s("id") }
    func s(_ key: String) -> String { if let v = raw[key] as? String { return v }; if let v = raw[key] as? NSNumber { return v.stringValue }; if let v=raw[key] as? [String]{return v.joined(separator:", ")}; return "" }
    func n(_ key: String) -> Double { (raw[key] as? NSNumber)?.doubleValue ?? Double(s(key)) ?? 0 }
    func b(_ key: String) -> Bool { raw[key] as? Bool ?? false }
    func rows(_ key: String) -> [Row] { (raw[key] as? [JSON] ?? []).map(Row.init) }
    func object(_ key: String) -> Row { Row(raw: raw[key] as? JSON ?? [:]) }
}
func rows(_ value: Any) -> [Row] { (value as? [JSON] ?? []).map(Row.init) }
func first(_ value: Any) throws -> Row { guard let row = rows(value).first else { throw APIError("No matching record was returned.") }; return row }
struct APIError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }
let rid = "3280f6c9-8d02-4091-bdd5-9e342b573706"
let accent = Color(red: 0.32, green: 0.17, blue: 0.27)
func money(_ n: Double) -> String { n.formatted(.currency(code: "GBP")) }
func title(_ s: String) -> String { s.replacingOccurrences(of: "_", with: " ").capitalized }
func nonempty(_ s: String, fallback: String) -> String { s.isEmpty ? fallback : s }
func nullable(_ s: String) -> Any { s.isEmpty ? NSNull() as Any : s as Any }

@MainActor final class API {
    var token: String?
    private let base = "https://khmooxevdkoaayfvbaki.supabase.co"
    static let key = "sb_publishable_tXh1744T0g-X0JM8Dh5hIQ_8Vh5aocZ"
    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSON? = nil, prefer:String="return=representation") async throws -> Any {
        guard var components = URLComponents(string: base + path) else { throw APIError("Invalid server address.") }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError("Invalid request.") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(Self.key, forHTTPHeaderField: "apikey")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(prefer, forHTTPHeaderField: "Prefer")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw APIError("Invalid server response.") }
        let value = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? NSNull()
        guard (200..<300).contains(http.statusCode) else {
            let e = value as? JSON ?? [:]
            throw APIError((e["message"] as? String) ?? (e["msg"] as? String) ?? (e["error_description"] as? String) ?? "Server error \(http.statusCode).")
        }
        return value
    }
    func rpc(_ name: String, _ body: JSON) async throws -> Any { try await request("/rest/v1/rpc/" + name, method: "POST", body: body) }
    func select(_ table: String, _ fields: String, _ filters: [(String,String)] = []) async throws -> [Row] {
        rows(try await request("/rest/v1/" + table, query: [URLQueryItem(name: "select", value: fields)] + filters.map { URLQueryItem(name: $0.0, value: $0.1) }))
    }
    func patch(_ table: String, id: String, _ body: JSON) async throws {
        let v = try await request("/rest/v1/" + table, method: "PATCH", query: [.init(name: "id", value: "eq." + id), .init(name: "restaurant_id", value: "eq." + rid)], body: body)
        guard !rows(v).isEmpty else { throw APIError("Update not permitted or record no longer exists.") }
    }
}
// Realtime carries invalidation signals only. All data is re-read through the authorized REST/RPC API.
@MainActor final class LiveConnection {
    private var connection: URLSessionWebSocketTask?
    private var runner: Task<Void,Never>?
    private var heartbeat: Task<Void,Never>?
    private var signature = ""
    func stop() {
        signature=""; runner?.cancel(); runner=nil; heartbeat?.cancel(); heartbeat=nil
        connection?.cancel(with:.goingAway,reason:nil); connection=nil
    }
    func configure(topics:[String], token:String?=nil, tables:[String]=[], onChange:@escaping @MainActor ()->Void) {
        let next=topics.joined(separator:"|")+"|"+(token ?? "")+"|"+tables.joined(separator:"|")
        guard next != signature else{return}
        stop(); guard !topics.isEmpty else{return}; signature=next
        runner=Task { [weak self] in
            var backoff:UInt64=1
            while !Task.isCancelled {
                guard let self, self.signature==next else{return}
                var url=URLComponents(string:"wss://khmooxevdkoaayfvbaki.supabase.co/realtime/v1/websocket")!
                url.queryItems=[.init(name:"apikey",value:API.key),.init(name:"vsn",value:"1.0.0")]
                let ws=URLSession.shared.webSocketTask(with:url.url!)
                self.connection=ws; ws.resume()
                do {
                    for (index,topic) in topics.enumerated() {
                        let ref=String(index+1)
                        let changes:[JSON]=tables.map{["event":"*","schema":"public","table":$0,"filter":"restaurant_id=eq."+rid]}
                        var payload:JSON=["config":["broadcast":["ack":false,"self":false],"presence":["enabled":false],"postgres_changes":changes,"private":false] as JSON]
                        if let token {payload["access_token"]=token}
                        try await Self.send(ws,["topic":"realtime:"+topic,"event":"phx_join","payload":payload,"ref":ref,"join_ref":ref])
                    }
                    self.heartbeat=Task {
                        while !Task.isCancelled {
                            do {try await Task.sleep(nanoseconds:20_000_000_000);try await Self.send(ws,["topic":"phoenix","event":"heartbeat","payload":JSON(),"ref":UUID().uuidString])}
                            catch {ws.cancel(with:.goingAway,reason:nil);return}
                        }
                    }
                    while !Task.isCancelled {
                        let message=try await ws.receive()
                        let data:Data
                        switch message {case .string(let value):data=Data(value.utf8);case .data(let value):data=value;@unknown default:continue}
                        guard let json=(try? JSONSerialization.jsonObject(with:data)) as? JSON else{continue}
                        let event=json["event"] as? String ?? ""
                        let payload=json["payload"] as? JSON ?? [:]
                        if ["phx_error","phx_close"].contains(event){throw APIError("Live channel disconnected.")}
                        if event=="phx_reply", (json["topic"] as? String) != "phoenix" {
                            guard payload["status"] as? String=="ok" else{throw APIError("Live channel unavailable.")}
                            backoff=1;onChange()
                        } else if ["broadcast","postgres_changes"].contains(event){onChange()}
                    }
                } catch { /* polling continues until the connection recovers */ }
                ws.cancel(with:.goingAway,reason:nil)
                guard self.signature==next,!Task.isCancelled else{return}
                self.heartbeat?.cancel();self.heartbeat=nil;self.connection=nil
                try? await Task.sleep(nanoseconds:backoff*1_000_000_000);backoff=min(backoff*2,15)
            }
        }
    }
    private static func send(_ socket:URLSessionWebSocketTask,_ body:JSON) async throws {
        let data=try JSONSerialization.data(withJSONObject:body)
        try await socket.send(.string(String(decoding:data,as:UTF8.self)))
    }
}
func wasCancelled(_ error:Error)->Bool {error is CancellationError || (error as NSError).domain==NSURLErrorDomain && (error as NSError).code==NSURLErrorCancelled}

@MainActor final class NativeNotifications:NSObject,UNUserNotificationCenterDelegate {
    static let shared=NativeNotifications()
    func enable() async -> Bool {
        let center=UNUserNotificationCenter.current()
        return (try? await center.requestAuthorization(options:[.alert,.badge,.sound])) ?? false
    }
    func send(_ title:String,_ message:String) {
        let content=UNMutableNotificationContent();content.title=title;content.body=message;content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil),withCompletionHandler:nil)
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void) {completionHandler([.banner,.list,.sound])}
}
struct Saved: Codable {
    var table = "", session = "", guest = "", host = "", name = "", order = "", access = "", tableName = "", invite = "", orderType = "dine_in"
}
enum Vault {
    static let key: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"restaurant.native.session",kSecAttrAccount as String:"customer"]
    static func load() -> Saved {
        var q = key; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }
    static func save(_ state: Saved) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        if SecItemUpdate(key as CFDictionary,[kSecValueData as String:data] as CFDictionary) == errSecItemNotFound {
            var q = key; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(q as CFDictionary,nil)
        }
    }
}
@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application:UIApplication,didFinishLaunchingWithOptions launchOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
        UNUserNotificationCenter.current().delegate=NativeNotifications.shared;return true
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name:"Default Configuration",sessionRole:connectingSceneSession.role)
        c.sceneClass = UIWindowScene.self; c.delegateClass = RestaurantSceneDelegate.self; return c
    }
}
final class RestaurantSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene:scene)
        let staff = Bundle.main.object(forInfoDictionaryKey:"RestaurantStaff") as? Bool ?? false
        w.rootViewController = UIHostingController(rootView: Group { if staff { StaffRoot() } else { CustomerRoot() } }.tint(accent))
        self.window = w; w.makeKeyAndVisible()
    }
}

@MainActor final class CustomerModel: ObservableObject {
    @Published var saved = Vault.load()
    @Published var menu:[Row] = []
    @Published var cats:[Row] = []
    @Published var cart:[Row] = []
    @Published var guests:[Row] = []
    @Published var requests:[Row] = []
    @Published var order:Row?; @Published var wifi:Row?
    @Published var error = ""
    @Published var notice = ""
    @Published var busy = false
    @Published var ended = false
    @Published var adding = false
    @Published var canSubmit = false
    @Published var sharing = true
    @Published var gate = ""
    @Published var candidate = ""
    @Published var candidateName = ""
    @Published var pendingInvite = ""
    @Published var local:[String:Int] = [:]
    @Published var brandName = "Table & Thyme"
    @Published var brandLogo = ""
    @Published var seats:[Row] = []
    private var lastSound = ""
    private var lastTrackedOrder = ""
    private var requestStatuses:[String:String]=[:]
    private var requestOrder=""
    private let live=LiveConnection()
    private var watching=true
    private var refreshTask:Task<Void,Never>?
    private var queued=false
    @Published var notificationPrompt=false
    @Published var notificationsEnabled=UserDefaults.standard.bool(forKey:"tt.native.notifications")
    @Published var inviteExpiry=""
    private var lastInvite=Date.distantPast
    func enableNotifications() async {
        notificationsEnabled=await NativeNotifications.shared.enable()
        UserDefaults.standard.set(notificationsEnabled,forKey:"tt.native.notifications")
        if !notificationsEnabled {notice="Notifications are disabled. Enable them in iPhone Settings."}
    }
    func watch() {
        guard watching,!ended else{live.stop();return}
        var topics:[String]=[]
        if tableActive {topics += ["tt-session:"+saved.session,"table-session-cart:"+saved.session]}
        if !saved.order.isEmpty {topics.append("tt-order:"+saved.order)}
        live.configure(topics:topics){[weak self] in Task{await self?.refresh()}}
    }
    func stopWatching(){watching=false;live.stop()}
    func resumeWatching(){watching=true;watch()}
    var tableLink:String {
        guard tableActive else{return ""}
        var c=URLComponents(string:"https://ahmiiraj123.github.io/Restaurants/")!
        c.queryItems=[.init(name:"table",value:saved.table)]
        return c.url?.absoluteString ?? ""
    }
    func loadInvite() async {
        guard tableActive,!saved.host.isEmpty else{return}
        let session=saved.session
        if let value=(try? await api.rpc("get_table_session_by_id",args())),let row=rows(value).first,saved.session==session,!ended{
            if !row.s("session_code").isEmpty {saved.invite=row.s("session_code");persist()}
            inviteExpiry=row.s("expires_at")
        }
    }
    private let api = API()
        private var loaded = false
    private var lastMenu = Date.distantPast
    private var lastWifi = Date.distantPast
    var locked: Bool { !saved.session.isEmpty || !saved.order.isEmpty }
    var tableActive: Bool { !saved.session.isEmpty && !ended }
    var basketCount: Int { tableActive ? cart.reduce(0){$0 + Int($1.n("quantity"))} : local.values.reduce(0,+) }
    var total: Double { tableActive ? cart.reduce(0){$0 + $1.n("quantity") * $1.n("unit_price")} : menu.reduce(0){$0 + $1.n("price") * Double(local[$1.id] ?? 0)} }
    func persist() { Vault.save(saved) }
    func act(_ work: () async throws -> Void) async {
        guard !busy else { return }; busy = true; error = ""
        await refreshTask?.value
        defer { busy = false; watch(); if queued {queued=false;Task{await self.refresh()}} }
        do { try await work() } catch { if !wasCancelled(error){self.error = error.localizedDescription} }
    }
    func boot() async { guard !loaded else {return};loaded=true;await refresh();watch() }
    func loadMenu() async throws {
        if let brand=(try? await api.select("restaurants","name,logo_url",[("id","eq."+rid),("limit","1")]))?.first { brandName=nonempty(brand.s("name"),fallback:"Table & Thyme");brandLogo=brand.s("logo_url") }
        async let items = api.select("menu_items","id,category_id,name,description,ingredients,allergens,price,image_url,sort_order,is_available,unavailable_reason",[("restaurant_id","eq."+rid),("order","sort_order.asc")])
        async let categories = api.select("menu_categories","id,name,sort_order",[("restaurant_id","eq."+rid),("is_active","eq.true"),("order","sort_order.asc")])
        let (i,c) = try await (items,categories); menu=i; cats=c; lastMenu=Date()
    }
    func args() -> JSON { ["p_qr_token":saved.table,"p_session_id":saved.session] }
    func credentials() -> JSON { ["p_order_id":saved.order,"p_qr_token":nullable(saved.table),"p_access_token":nullable(saved.access)] }
    func inspect(_ raw:String) async {
        await act {
            guard !self.locked else { throw APIError("You already have an active order or table.") }
            guard let url=URLComponents(string:raw.trimmingCharacters(in:.whitespacesAndNewlines)), url.scheme=="https", url.host=="ahmiiraj123.github.io", url.path=="/Restaurants/" || url.path=="/Restaurants/index.html" || url.path=="/Restaurants" else { throw APIError("Scan a valid restaurant table QR.") }
            guard let token=url.queryItems?.first(where:{$0.name=="table"})?.value, !token.isEmpty else {
                if url.queryItems?.contains(where:{$0.name=="mode" && $0.value=="tableless"}) == true { self.notice="Browse the menu to place a tableless order."; return }
                throw APIError("This QR does not contain a table.")
            }
            let t=try first(await self.api.rpc("get_qr_table",["p_qr_token":token]))
            let state=rows(try await self.api.rpc("get_table_session_state",["p_qr_token":token])).first
            self.candidate=token; self.candidateName=t.s("table_name"); self.pendingInvite=""
            if state != nil {
                let sharing=rows(try await self.api.rpc("get_table_session_sharing_status",["p_qr_token":token])).first
                guard sharing?.raw["sharing_enabled"] as? Bool != false else { throw APIError("This table is not accepting guests.") }
                self.gate="join"
            } else {
                guard !["unavailable","needs_cleaning","cleaning","recently_served"].contains(t.s("availability_status")) else { throw APIError("This table is unavailable.") }
                self.gate="host"
            }
        }
    }
    func join(name:String,code:String) async {
        await act {
            guard !self.locked, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !self.candidate.isEmpty else { throw APIError("Enter your name.") }
            let host=self.gate=="host"; let token=self.candidate
            let row:Row
            if host {
                row=try first(await self.api.rpc("get_or_create_table_session",["p_qr_token":token,"p_host_name":name]))
                guard row.b("is_new") else { self.gate="join"; throw APIError("Someone else opened the table. Enter their code.") }
            } else {
                guard code.count==6,code.allSatisfy(\.isNumber) else { throw APIError("Enter the six-digit joining code.") }
                let joined=try first(await self.api.rpc("join_table_session",["p_qr_token":token,"p_code":code]))
                row=try first(await self.api.rpc("get_table_session_by_id",["p_qr_token":token,"p_session_id":joined.s("session_id")]))
            }
            let session=row.s("session_id"); guard !session.isEmpty else { throw APIError("Session unavailable.") }
            let guest=UUID().uuidString.lowercased(), hostKey=host ? UUID().uuidString.lowercased() : ""
            if host {
                guard (try await self.api.rpc("claim_table_session_host",["p_qr_token":token,"p_session_id":session,"p_host_name":name,"p_host_token":hostKey])) as? Bool == true else { throw APIError("Host verification failed.") }
            }
            try await self.api.rpc("register_table_session_guest",["p_qr_token":token,"p_session_id":session,"p_guest_token":guest,"p_guest_name":name])
            self.saved=Saved(table:token,session:session,guest:guest,host:hostKey,name:name,order:row.s("order_id"),access:"",tableName:self.candidateName,invite:host ? row.s("session_code") : "",orderType:"dine_in")
            self.persist(); self.gate=""; self.local=[:]; try await self.refreshData()
        }
    }
    func refresh() async {
        guard !ended else{return}
        if busy {queued=true;return}
        if let task=refreshTask {queued=true;await task.value;return}
        // SwiftUI may cancel a pull-to-refresh when the content changes; do not cancel the underlying read.
        let task=Task { [weak self] in
            guard let self else{return}
            repeat {
                self.queued=false
                do {try await self.refreshData();self.error=""} catch {if !wasCancelled(error){self.error=error.localizedDescription}}
                if Date().timeIntervalSince(self.lastMenu)>60 {do{try await self.loadMenu()}catch{if !wasCancelled(error),self.menu.isEmpty{self.error=error.localizedDescription}}}
                self.watch()
            } while self.queued && !self.busy && !self.ended
            self.refreshTask=nil
        }
        refreshTask=task;await task.value
    }
    func refreshData() async throws {
        if tableActive {
            let value=try await api.rpc("get_tt_session_watch",["p_qr_token":saved.table,"p_session_id":saved.session,"p_include_extras":true])
            let snapshot=Row(raw:value as? JSON ?? [:])
            let state=snapshot.object("state")
            if state.s("session_id").isEmpty {
                if !rows(try await api.rpc("get_ended_table_session",args())).isEmpty {ended=true;adding=false;return}
                throw APIError("Could not verify this table session. Your table is still saved.")
            }
            guard state.s("session_id")==saved.session else{throw APIError("Unexpected table response.")}
            if state.s("session_status")=="closed" || !state.s("ended_at").isEmpty {ended=true;adding=false;return}
            guard state.s("session_status")=="active" else{throw APIError("Could not verify this table session.")}
            if !state.s("order_id").isEmpty,state.s("order_id") != saved.order {saved.order=state.s("order_id");persist();adding=false;cart=[];order=nil;lastWifi=Date.distantPast;wifi=nil}
            let extras=snapshot.object("extras")
            if saved.order.isEmpty || adding, extras.raw["cart"] is [JSON] {cart=extras.rows("cart")}
            canSubmit = !saved.host.isEmpty || extras.object("permission").b("allow_guest_submit")
            if extras.object("guests").raw["guests"] is [JSON] {guests=extras.object("guests").rows("guests")}
            if Date().timeIntervalSince(lastInvite)>30 {
                lastInvite=Date()
                if let result=try? await api.rpc("get_table_session_sharing_status",["p_qr_token":saved.table]),let row=rows(result).first{sharing=row.raw["sharing_enabled"] as? Bool != false}
                await loadInvite()
            }
        }
        if !saved.order.isEmpty {
            let snapshot=try await api.rpc("get_tt_tracking_snapshot",credentials()) as? JSON ?? [:]
            if let r=snapshot["order"] as? JSON {
                var updated=r; if let payment=snapshot["payment"] as? String{updated["payment_status"]=payment}
                let incoming=Row(raw:updated),status=incoming.s("status")
                if lastTrackedOrder==saved.order,!lastSound.isEmpty,lastSound != status {
                    if UserDefaults.standard.bool(forKey:"tt.native.sound"){AudioServicesPlaySystemSound(1057)}
                    if notificationsEnabled {NativeNotifications.shared.send("Order #"+incoming.s("order_number"),"Your order is now "+title(status).lowercased()+".")}
                }
                if lastTrackedOrder != saved.order,!notificationsEnabled,!UserDefaults.standard.bool(forKey:"tt.native.notificationAsked"),!["completed","cancelled"].contains(status){notificationPrompt=true;UserDefaults.standard.set(true,forKey:"tt.native.notificationAsked")}
                order=incoming;lastTrackedOrder=saved.order;lastSound=status

            } else { throw APIError("Could not load your order.") }
            if !tableActive, !saved.access.isEmpty, !((order?.s("table_qr_token") ?? "").isEmpty) { try await restoreSeat() };if tableActive {
                let fetched=rows(try await api.rpc("get_qr_service_requests",["p_qr_token":saved.table])).filter{$0.s("order_id")==saved.order || $0.s("order_id").isEmpty}
                if requestOrder != saved.order {requestStatuses=[:];requestOrder=saved.order}
                for r in fetched {
                    let status=r.s("status"),previous=requestStatuses[r.id]
                    if notificationsEnabled,let previous,previous != status,["acknowledged","accepted","completed"].contains(status) {
                        NativeNotifications.shared.send("Help request update",status=="completed" ? "Your request has been resolved." : "A team member is on the way to help you shortly.")
                    }
                    requestStatuses[r.id]=status
                }
                requests=fetched
            }
            if Date().timeIntervalSince(lastWifi)>60 {
                if let result=try? await api.rpc("get_order_guest_wifi",credentials()){wifi=rows(result).first;lastWifi=Date()}
            }
        }
    }
    func change(_ id:String, delta:Int) async {
        await act {
            guard self.saved.order.isEmpty || self.adding, !self.ended else { throw APIError("This order is not editable.") }
            if self.tableActive {
                try await self.api.rpc("change_table_session_cart_item",["p_qr_token":self.saved.table,"p_session_id":self.saved.session,"p_menu_item_id":id,"p_delta":delta,"p_guest_label":self.saved.name,"p_guest_token":self.saved.guest])
                self.cart=rows(try await self.api.rpc("get_table_session_cart",self.args()));self.queued=true
            } else { self.local[id]=max(0,(self.local[id] ?? 0)+delta) }
        }
    }
    func checkout(name:String,notes:String,type:String) async {
        await act {
            guard self.basketCount>0,!self.ended else { throw APIError("Your basket is empty.") }
            var body:JSON=["p_customer_name":self.tableActive ? self.saved.name : name,"p_customer_notes":notes,"p_order_type":self.tableActive ? "dine_in":type]
            let result:Any
            if self.tableActive {
                guard self.canSubmit else { throw APIError("Only the table host may submit the order.") }
                body["p_items"]=[JSON](); body["p_qr_token"]=self.saved.table; body["p_session_id"]=self.saved.session; body["p_host_token"]=nullable(self.saved.host)
                result=try await self.api.rpc("submit_qr_order_with_session_v2",body)
            } else {
                guard self.saved.order.isEmpty else { throw APIError("This order cannot be modified here.") }
                body["p_items"]=self.local.filter{$0.value>0}.map{["menu_item_id":$0.key,"quantity":$0.value] as JSON}
                result=try await self.api.rpc("submit_qr_order",body)
            }
            let row=try first(result); guard !row.s("order_id").isEmpty else { throw APIError("Order submitted but tracking details unavailable. Ask staff before retrying.") }
            self.saved.order=row.s("order_id"); self.saved.access=row.s("customer_access_token"); self.saved.orderType=type; self.persist(); self.local=[:];self.cart=[];self.adding=false;try await self.refreshData()
        }
    }
    func permission(_ allow:Bool) async { await act {
        guard !self.saved.host.isEmpty else { return }
        let result=try await self.api.rpc("set_table_session_order_permission_v2",["p_qr_token":self.saved.table,"p_session_id":self.saved.session,"p_host_token":self.saved.host,"p_allow_guest_submit":allow])
        guard result as? Bool == allow else { throw APIError("Permission change not confirmed.") }; self.notice="Ordering permission saved.";self.queued=true
    } }
    func setSharing(_ enabled:Bool) async { await act {
        let result=try await self.api.rpc("set_table_session_sharing",["p_session_id":self.saved.session,"p_host_token":self.saved.host,"p_sharing_enabled":enabled])
        guard result as? Bool == enabled else { throw APIError("Sharing change not confirmed.") }; self.sharing=enabled;self.queued=true
    } }
    func help(_ type:String,message:String="") async { await act {
        guard self.tableActive else { throw APIError("Join a table first.") }
        var body:JSON=["p_qr_token":self.saved.table,"p_request_type":type,"p_message":nullable(message)]
        if !self.saved.order.isEmpty { body["p_order_id"]=self.saved.order }
        try await self.api.rpc("submit_service_request",body);self.notice="Request sent. A team member has been notified.";try await self.refreshData()
    } }
    var receiptLink:String {
        guard !saved.order.isEmpty, !ended else{return ""}
        var c=URLComponents(string:"https://ahmiiraj123.github.io/Restaurants/order-status.html")!
        c.queryItems=[.init(name:"order",value:saved.order),.init(name:"receipt",value:"1")]+(saved.table.isEmpty ? [.init(name:"access",value:saved.access)]:[.init(name:"table",value:saved.table)])
        return c.url?.absoluteString ?? ""
    }
    func openTracking(_ link:String) async {await act{
        guard !self.locked,let c=URLComponents(string:link),c.scheme=="https",c.host=="ahmiiraj123.github.io",c.path=="/Restaurants/order-status.html",let id=c.queryItems?.first(where:{$0.name=="order"})?.value,let access=c.queryItems?.first(where:{$0.name=="access"})?.value,!id.isEmpty,!access.isEmpty else{throw APIError("Use your original private tracking link.")}
        let result=try first(await self.api.rpc("get_order_status_by_access_token",["p_order_id":id,"p_access_token":access]))
        self.saved.order=id;self.saved.access=access;self.saved.orderType=result.s("order_type");self.persist();try await self.refreshData()
    }}
    func findSeats() async {await act{guard !self.saved.access.isEmpty,!self.tableActive else{return};self.seats=rows(try await self.api.rpc("available_tables_for_order",["p_order_id":self.saved.order,"p_access_token":self.saved.access]))}}
    func seat(_ table:String) async {await act{guard !self.saved.access.isEmpty,!table.isEmpty,!self.tableActive else{return};_ = try await self.api.rpc("seat_existing_order",["p_order_id":self.saved.order,"p_table_id":table,"p_access_token":self.saved.access]);try await self.restoreSeat();try await self.refreshData()}}
    func restoreSeat() async throws {
        guard !saved.access.isEmpty,!saved.order.isEmpty,!tableActive else{return}
        guard let r=rows(try await api.rpc("get_seated_order_session",["p_order_id":saved.order,"p_access_token":saved.access])).first else{return}
        let token=r.s("table_qr_token"), id=r.s("session_id");guard !token.isEmpty,!id.isEmpty else{return}
        let guest=UUID().uuidString.lowercased();_ = try await api.rpc("register_table_session_guest",["p_qr_token":token,"p_session_id":id,"p_guest_token":guest,"p_guest_name":r.s("guest_name")])
        let t=try first(await api.rpc("get_qr_table",["p_qr_token":token]));saved.table=token;saved.session=id;saved.host=saved.access;saved.guest=guest;saved.name=r.s("guest_name");saved.tableName=t.s("table_name");saved.invite=r.s("session_code");persist();seats=[]
    }
    func depart() async {await act{guard self.tableActive else{return};_ = try await self.api.rpc("customer_mark_departing",["p_order_id":self.saved.order,"p_qr_token":self.saved.table]);self.notice="Thanks for letting us know. Staff will clean and reset the table."}}
    func water(_ type:String,_ size:String) async {await act{guard self.tableActive,!self.saved.order.isEmpty else{return};_ = try await self.api.rpc("append_to_order_v2",["p_order_id":self.saved.order,"p_qr_token":self.saved.table,"p_items":[JSON](),"p_water_type":type,"p_water_size":size,"p_host_token":nullable(self.saved.host)]);_ = try await self.api.rpc("submit_service_request",["p_qr_token":self.saved.table,"p_order_id":self.saved.order,"p_request_type":"water","p_message":type+" Water ("+size+")"]);self.notice="Water added to your order.";try await self.refreshData()}}
    func review(_ email:String,_ food:Int,_ service:Int,_ comments:String) async {await act{guard !email.isEmpty,!self.saved.order.isEmpty else{throw APIError("Enter your email address.")};_ = try await self.api.rpc("submit_customer_review",["p_order_id":self.saved.order,"p_qr_token":nullable(self.saved.table),"p_email":email,"p_food_rating":food,"p_service_rating":service,"p_comments":nullable(comments)]);self.notice="Thank you for your feedback."}}
    func home() { if tableActive && order?.s("status")=="cancelled" {notice="This order was cancelled. Your table remains connected until the restaurant ends the session.";return}; guard ended || (!tableActive && (["cancelled","completed"].contains(order?.s("status") ?? "") || (saved.orderType=="takeaway" && order?.s("status")=="served"))) else { return }; saved=Saved();persist();order=nil;wifi=nil;cart=[];guests=[];requests=[];ended=false;adding=false;local=[:];lastWifi=Date.distantPast;lastInvite=Date.distantPast;lastTrackedOrder="";lastSound="";requestStatuses=[:];requestOrder="";live.stop() }
}

struct NativeScanner: UIViewControllerRepresentable {
    let receive:(String)->Void
    func makeCoordinator()->Coordinator { Coordinator(receive) }
    func makeUIViewController(context:Context)->DataScannerViewController {
        let v=DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],qualityLevel:.balanced, recognizesMultipleItems:false,isHighFrameRateTrackingEnabled:false,isPinchToZoomEnabled:true,isGuidanceEnabled:true,isHighlightingEnabled:true)
        v.delegate=context.coordinator; try? v.startScanning();return v
    }
    func updateUIViewController(_ uiViewController:DataScannerViewController,context:Context) {}
    static func dismantleUIViewController(_ uiViewController:DataScannerViewController,coordinator:Coordinator){uiViewController.stopScanning()}
    class Coordinator:NSObject,DataScannerViewControllerDelegate {
        let receive:(String)->Void;var done=false;init(_ receive:@escaping(String)->Void){self.receive=receive}
        func dataScanner(_ dataScanner:DataScannerViewController,didAdd addedItems:[RecognizedItem],allItems:[RecognizedItem]){
            guard !done else{return};for i in addedItems { if case .barcode(let b)=i,let value=b.payloadStringValue {done=true;dataScanner.stopScanning();receive(value);break} }
        }
    }
}
enum TT {
    static let ink=Color(hex:0x302123), plum=Color(hex:0x4a2331), deep=Color(hex:0x351923), copper=Color(hex:0x925138), peach=Color(hex:0xefc8b0), ivory=Color(hex:0xfbF6ee), paper=Color(hex:0xfffdf9), blush=Color(hex:0xf6e9e4), muted=Color(hex:0x6d5556), line=Color(hex:0xe8d9d0)
    static let navy=Color(hex:0x15223b), blue=Color(hex:0x3656c9), staffBG=Color(hex:0xf3f5f9), staffText=Color(hex:0x172137), staffMuted=Color(hex:0x68758a), staffLine=Color(hex:0xe1e5ed)
    static let update="14 Dec 2026 • 04:09 GMT"
}
extension Color { init(hex:UInt32){self.init(red:Double((hex>>16)&255)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255)} }
struct TTButton:ButtonStyle {
    var light=false;var staff=false;var compact=false
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(.system(size:compact ? 12:14,weight:.semibold)).foregroundStyle(light ? (staff ? TT.staffText:TT.plum):Color.white)
            .padding(.horizontal,compact ? 11:15).padding(.vertical,compact ? 9:12)
            .background(light ? (staff ? Color(hex:0xe9edf6):TT.blush):(staff ? TT.blue:TT.plum),in:RoundedRectangle(cornerRadius:10))
            .opacity(configuration.isPressed ? 0.77:1)
    }
}
struct TTCard:ViewModifier {
    var staff=false;var inset:CGFloat=16
    func body(content:Content)->some View {
        content.padding(inset).frame(maxWidth:.infinity,alignment:.leading)
            .background(staff ? Color.white:TT.paper,in:RoundedRectangle(cornerRadius:staff ? 13:17))
            .overlay(RoundedRectangle(cornerRadius:staff ? 13:17).strokeBorder(staff ? TT.staffLine:TT.line,lineWidth:1))
            .shadow(color:(staff ? TT.navy:TT.deep).opacity(0.045),radius:8,x:0,y:3)
    }
}
extension View {
    func ttCard(staff:Bool=false,inset:CGFloat=16)->some View {modifier(TTCard(staff:staff,inset:inset))}
}
struct Kicker:View { let value:String;var body:some View{Text(value.uppercased()).font(.system(size:10,weight:.heavy)).tracking(1.25).foregroundStyle(TT.copper)} }
struct PText:View {let value:String;var size:CGFloat=26;var body:some View{Text(value).font(.system(size:size,weight:.medium,design:.serif)).tracking(-0.9).foregroundStyle(TT.deep)}}
struct StatusPill: View {
    let value:String;var staff=false
    var body:some View {Text(title(value)).font(.system(size:11,weight:.semibold)).padding(.horizontal,10).padding(.vertical,6).foregroundStyle(staff ? TT.navy:TT.plum).background(staff ? Color(hex:0xe8edf7):TT.blush,in:Capsule())}
}
struct BrandMark:View {
    let logo:String;var staff=false
    var body:some View {
        ZStack {RoundedRectangle(cornerRadius:10).fill(staff ? TT.blue:TT.plum);if let comma=logo.firstIndex(of:","),let data=Data(base64Encoded:String(logo[logo.index(after:comma)...])),let image=UIImage(data:data){Image(uiImage:image).resizable().scaledToFit().padding(3)}else{Image(systemName:"leaf.fill").font(.system(size:22,weight:.medium)).foregroundStyle(.white)}}.frame(width:staff ? 34:34,height:34)
    }
}
struct QRPicture:View {
    let code:String
    var body: some View {
        if let filter=CIFilter(name:"CIQRCodeGenerator",parameters:["inputMessage":Data(code.utf8),"inputCorrectionLevel":"M"]),let image=filter.outputImage,let cg=CIContext().createCGImage(image.transformed(by:CGAffineTransform(scaleX:8,y:8)),from:image.extent.applying(CGAffineTransform(scaleX:8,y:8))){
            Image(uiImage:UIImage(cgImage:cg)).interpolation(.none).resizable().scaledToFit().padding(8).background(Color.white)
        }
    }
}
func decodeImage(_ value:String)->UIImage?{guard value.hasPrefix("data:image/"),let comma=value.firstIndex(of:","),let data=Data(base64Encoded:String(value[value.index(after:comma)...])) else{return nil};return UIImage(data:data)}
func receiptPDF(_ order:Row, brand:String)->URL? {
    let page=CGRect(x:0,y:0,width:595,height:842)
    let url=FileManager.default.temporaryDirectory.appendingPathComponent("Receipt-"+UUID().uuidString+".pdf")
    let renderer=UIGraphicsPDFRenderer(bounds:page)
    let bodyFont=UIFont.systemFont(ofSize:12), boldFont=UIFont.boldSystemFont(ofSize:12)
    let ink=UIColor(red:0.19,green:0.13,blue:0.14,alpha:1)
    func draw(_ x:String,_ rect:CGRect,_ font:UIFont?=nil) { (x as NSString).draw(in:rect,withAttributes:[.font:font ?? bodyFont,.foregroundColor:ink]) }
    let items=order.rows("order_items").isEmpty ? order.rows("items"):order.rows("order_items")
    do {try renderer.writePDF(to:url){ctx in
        var y:CGFloat=0
        func header(){ctx.beginPage();draw(brand,CGRect(x:36,y:36,width:520,height:36),UIFont.systemFont(ofSize:28,weight:.bold));draw("Order #"+order.s("order_number")+"  •  "+title(nonempty(order.s("payment_status"),fallback:"unknown")),CGRect(x:36,y:85,width:520,height:22),boldFont);draw("Item",CGRect(x:36,y:120,width:285,height:24),boldFont);draw("Qty       Unit          Total",CGRect(x:360,y:120,width:200,height:24),boldFont);y=153}
        header()
        for i in items where !["pending","rejected","cancelled"].contains(i.s("item_status")){
            if y>740{header()}
            draw(nonempty(i.s("item_name"),fallback:i.s("name"))+" "+i.s("purchaser_name"),CGRect(x:36,y:y,width:310,height:38));draw(String(Int(i.n("quantity"))),CGRect(x:362,y:y,width:38,height:24));draw(money(i.n("unit_price")),CGRect(x:407,y:y,width:70,height:24));draw(money(i.n("line_total")),CGRect(x:482,y:y,width:76,height:24));y+=39
        }
        if y>738{header()};draw("Grand total (GBP): "+money(order.n("subtotal")),CGRect(x:36,y:y+8,width:520,height:26),UIFont.boldSystemFont(ofSize:17));draw("Thank you for dining with us. Not a VAT invoice.",CGRect(x:36,y:y+44,width:520,height:30))
    };return url}catch{return nil}
}
@MainActor final class RestaurantMusic:ObservableObject {
    private var player:AVQueuePlayer?
    private var looper:AVPlayerLooper?
    func play(){if player==nil,let url=URL(string:"https://ahmiiraj123.github.io/Restaurants/thyme-evening-loop.mp3"){let queue=AVQueuePlayer();queue.volume=0.35;looper=AVPlayerLooper(player:queue,templateItem:AVPlayerItem(url:url));player=queue};player?.play()}
    func pause(){player?.pause()}
}
struct CustomerRoot: View {
    @StateObject private var m=CustomerModel()
    @State private var scan=false
    @State private var scanDialog=false
    @State private var link=""
    @State private var trackingLink=""
    @State private var name=""
    @State private var code=""
    @State private var notes=""
    @State private var kind="dine_in"
    @State private var category=""
    @State private var search=""
    @State private var basket=false
    @State private var share=false
    @State private var showReceiptQR=false
    @State private var showWater=false
    @State private var showOther=false
    @State private var otherMessage=""
    @State private var waterType="Still"
    @State private var waterSize="330ml"
    @State private var reviewEmail=""
    @State private var foodRating=5
    @State private var serviceRating=5
    @State private var reviewComments=""
    @State private var showTrack=false
    @State private var showWifiHelp=false
    @State private var pdfURL:URL?
    @State private var showPDF=false
    @AppStorage("tt.native.sound") private var sound=false
    @AppStorage("tt.native.music") private var musicEnabled=true
    @StateObject private var music=RestaurantMusic()
    @State private var musicActivated=false
    @Environment(\.scenePhase) private var phase
    var inMenu:Bool{!m.ended && (m.saved.order.isEmpty || m.adding) && m.gate.isEmpty}
    var body:some View {
        NavigationStack{
            VStack(spacing:0){
                header
                if m.busy{ProgressView().tint(TT.copper).frame(maxWidth:.infinity).padding(.vertical,3)}
                ScrollViewReader{proxy in
                    ScrollView{
                        VStack(alignment:.leading,spacing:16){
                            if !m.error.isEmpty{notice(m.error,bad:true)}
                            if !m.notice.isEmpty{notice(m.notice)}
                            if m.ended{endedView}
                            else if !m.gate.isEmpty{joinView}
                            else if inMenu{menuView(proxy)}
                            else{tracking}
                        }.padding(.horizontal,15).padding(.top,10).padding(.bottom,20)
                    }.refreshable{await m.refresh()}
                }
                if inMenu {basketBar}
            }.foregroundStyle(TT.ink).background(TT.ivory).toolbar(.hidden,for:.navigationBar).simultaneousGesture(TapGesture().onEnded{if musicEnabled && !musicActivated{musicActivated=true;music.play()}}).onChange(of:phase){p in if p == .active && musicActivated && musicEnabled{music.play()}else{music.pause()}}
                .preferredColorScheme(.light)
                .sheet(isPresented:$scan){NavigationStack{NativeScanner{value in scan=false;Task{await m.inspect(value)}}.navigationTitle("Scan your table QR").navigationBarTitleDisplayMode(.inline).toolbar{Button("Close"){scan=false}}}}
                .sheet(isPresented:$scanDialog){scannerSheet}
                .sheet(isPresented:$basket){basketView}
                .sheet(isPresented:$share){shareView}
                .sheet(isPresented:$showWater){waterView}
                .sheet(isPresented:$showPDF){if let pdfURL {NavigationStack{PDFKitView(url:pdfURL).navigationTitle("Receipt").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.navigationBarLeading){Button("Close"){showPDF=false}};ToolbarItem(placement:.navigationBarTrailing){ShareLink(item:pdfURL)}}}}}
                .alert("Something else",isPresented:$showOther){TextField("What do you need?",text:$otherMessage);Button("Send"){Task{await m.help("other",message:otherMessage)}};Button("Cancel",role:.cancel){}}
                .task{await m.boot();while !Task.isCancelled{do{try await Task.sleep(nanoseconds:3_000_000_000)}catch{break};if phase == .active{await m.refresh()}}}
                .onChange(of:phase){p in if p == .active{Task{m.resumeWatching();await m.refresh()}}else{m.stopWatching()}}
                .alert("Get order updates",isPresented:$m.notificationPrompt){Button("Enable notifications"){Task{await m.enableNotifications()}};Button("Not now",role:.cancel){}}message:{Text("Receive order and service request updates while the app is connected.")}

        }.tint(TT.plum)
    }
    var header:some View {
        VStack(alignment:.leading,spacing:8){
            HStack(spacing:10){
                BrandMark(logo:m.brandLogo)
                VStack(alignment:.leading,spacing:3){Text(m.brandName).font(.system(size:23,weight:.bold,design:.serif)).tracking(-0.9).foregroundStyle(TT.deep);Kicker(value:inMenu ? "Dine at your table":"Live order tracking")}
                Spacer()
                Button{sound.toggle()}label:{Image(systemName:sound ? "speaker.wave.2.fill":"speaker.slash").font(.system(size:16,weight:.semibold)).padding(9).background(TT.paper,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).strokeBorder(TT.line))}
                Button{musicEnabled.toggle();musicActivated=true;if musicEnabled{music.play()}else{music.pause()}}label:{Image(systemName:musicEnabled ? "music.note":"music.note").overlay{if !musicEnabled{Rectangle().frame(width:22,height:2).rotationEffect(.degrees(-42))}}.font(.system(size:16,weight:.semibold)).padding(9).background(TT.paper,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).strokeBorder(TT.line))}
            }
            Text("Last updated: "+TT.update).font(.system(size:10)).foregroundStyle(TT.muted)
        }.padding(.horizontal,15).padding(.vertical,10).background(TT.ivory).overlay(alignment:.bottom){Rectangle().fill(TT.line).frame(height:1)}
    }
    func notice(_ text:String,bad:Bool=false)->some View{Text(text).font(.system(size:13)).foregroundStyle(bad ? Color(hex:0x82372b):TT.ink).padding(12).frame(maxWidth:.infinity,alignment:.leading).background(bad ? Color(hex:0xf8e6e1):TT.blush,in:RoundedRectangle(cornerRadius:10)).overlay(RoundedRectangle(cornerRadius:10).strokeBorder(TT.line))}
    var joinView:some View{
        VStack(alignment:.leading,spacing:14){PText(value:m.gate=="host" ? "Welcome to "+m.candidateName:"Join this table",size:30);Text(m.gate=="host" ? "Enter your name to start a table session.":"This table already has a session. Enter the joining code shared by the host.").foregroundStyle(TT.muted)
            TextField("Your name",text:$name).textFieldStyle(.roundedBorder)
            if m.gate=="join"{TextField("6-digit joining code",text:$code).keyboardType(.numberPad).textFieldStyle(.roundedBorder)}
            Button(m.gate=="host" ? "Start table session":"Join table"){Task{await m.join(name:name,code:code)}}.buttonStyle(TTButton()).disabled(m.busy)
            Button("Choose another table"){m.gate="";m.candidate="";m.error=""}.buttonStyle(TTButton(light:true))
        }.ttCard()
    }
    func menuView(_ proxy:ScrollViewProxy)->some View {
        VStack(alignment:.leading,spacing:16){
            if !m.locked {Button{scanDialog=true}label:{Label("Scan table QR",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)}.buttonStyle(TTButton())}
            if m.adding{Button{m.adding=false}label:{Label("Go back to order",systemImage:"arrow.left")}.buttonStyle(TTButton());Text("Return to your current order without submitting anything.").font(.caption).foregroundStyle(TT.muted)}
            hero(proxy)
            if m.tableActive {notice("You're ordering from "+m.saved.tableName+".")}
            else {notice("Browse the menu. For dine-in orders, your table will be assigned when you arrive.")}
            HStack(alignment:.bottom){VStack(alignment:.leading,spacing:4){Kicker(value:"Made with care");PText(value:"Explore the menu",size:34);Text("Tap + to add favourites to your basket").font(.caption).foregroundStyle(TT.muted)};Spacer();Text("GBP · live menu").font(.system(size:10)).foregroundStyle(TT.muted)}
                .id("menu")
            VStack(alignment:.leading,spacing:9){
                ScrollView(.horizontal,showsIndicators:false){HStack(spacing:7){categoryButton("All dishes",id:"");ForEach(m.cats){c in categoryButton(c.s("name"),id:c.id)}}}
                HStack{Image(systemName:"magnifyingglass").foregroundStyle(TT.muted);TextField("Search dishes…",text:$search)}.padding(10).background(TT.paper,in:RoundedRectangle(cornerRadius:9)).overlay(RoundedRectangle(cornerRadius:9).strokeBorder(TT.line))
            }.ttCard(inset:9)
            LazyVStack(spacing:16){ForEach(m.menu.filter{(category.isEmpty || $0.s("category_id")==category) && (search.isEmpty || ($0.s("name")+" "+$0.s("description")+" "+$0.s("ingredients")).localizedCaseInsensitiveContains(search))}){dish in dishCard(dish)}}
            if m.tableActive && !m.adding{VStack(alignment:.leading,spacing:12){PText(value:"Your orders",size:25);Text("Your recent orders appear here.").font(.subheadline).foregroundStyle(TT.muted);PText(value:"Need anything?",size:25);Button{Task{await m.help("clean_table")}}label:{Label("Request table cleaning",systemImage:"sparkles")}.buttonStyle(TTButton(light:true))}.ttCard()}
            if !m.locked{DisclosureGroup("Track an existing order",isExpanded:$showTrack){TextField("Order tracking link",text:$trackingLink).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never);Button("Open order"){Task{await m.openTracking(trackingLink)}}.buttonStyle(TTButton())}.ttCard()}
            Text(m.brandName.uppercased()+" · ONLINE ORDERING").font(.system(size:10,weight:.medium)).tracking(1).foregroundStyle(TT.muted).frame(maxWidth:.infinity)
        }
    }
    func hero(_ proxy:ScrollViewProxy)->some View {
        VStack(alignment:.leading,spacing:12){
            Text("FRESHLY PREPARED · THOUGHTFULLY SERVED").font(.system(size:9,weight:.heavy)).tracking(1.15).foregroundStyle(TT.peach)
            Text("Good food.\nGood company.").font(.system(size:34,weight:.regular,design:.serif)).tracking(-1.7).foregroundStyle(TT.ivory).fixedSize(horizontal:false,vertical:true)
            Text("Browse our menu, choose your favourites and send your order directly to the kitchen.").font(.system(size:15)).foregroundStyle(Color(hex:0xf4e5dc))
            Text(m.saved.tableName.isEmpty ? "No table selected":m.saved.tableName).font(.system(size:12,weight:.medium)).padding(.horizontal,11).padding(.vertical,7).background(.white.opacity(0.1),in:Capsule()).foregroundStyle(TT.ivory)
            HStack(spacing:8){
                Button{withAnimation{proxy.scrollTo("menu",anchor:.top)}}label:{Label("Explore the menu",systemImage:"book").font(.system(size:12,weight:.bold)).padding(11).background(TT.peach,in:RoundedRectangle(cornerRadius:9)).foregroundStyle(TT.deep)}
                if m.tableActive{Button{share=true}label:{Label("Share this table",systemImage:"person.2").font(.system(size:12,weight:.bold)).padding(11).foregroundStyle(TT.ivory).overlay(RoundedRectangle(cornerRadius:9).strokeBorder(TT.peach.opacity(0.45)))}}
            }
        }.padding(17).frame(maxWidth:.infinity,alignment:.leading).background(RadialGradient(colors:[Color(hex:0x744452),TT.deep],center:.topTrailing,startRadius:1,endRadius:310),in:RoundedRectangle(cornerRadius:17))
    }
    func categoryButton(_ label:String,id:String)->some View{Button{category=id}label:{Text(label).font(.system(size:13,weight:.semibold)).padding(.horizontal,12).padding(.vertical,11).foregroundStyle(category==id ? .white:TT.plum).background(category==id ? TT.plum:TT.blush,in:Capsule())}}
    func dishCard(_ dish:Row)->some View{
        VStack(alignment:.leading,spacing:0){
            GeometryReader{geo in
                ZStack{RadialGradient(colors:[TT.paper,Color(hex:0xf0ddd0)],center:.center,startRadius:20,endRadius:180);if let ui=decodeImage(dish.s("image_url")){Image(uiImage:ui).resizable().scaledToFill()}else if let url=URL(string:dish.s("image_url")),url.scheme=="https"{AsyncImage(url:url){image in image.resizable().scaledToFill()}placeholder:{Image(systemName:"fork.knife.circle").font(.system(size:60)).foregroundStyle(TT.copper)}}else{Image(systemName:"fork.knife.circle").font(.system(size:60)).foregroundStyle(TT.copper)}}
                    .frame(width:geo.size.width,height:geo.size.height).clipped()
            }.aspectRatio(2.45,contentMode:.fit).frame(maxHeight:154)
            VStack(alignment:.leading,spacing:8){
                Kicker(value:m.cats.first(where:{$0.id==dish.s("category_id")})?.s("name") ?? "Menu")
                PText(value:dish.s("name"),size:23)
                if !dish.s("description").isEmpty{Text(dish.s("description")).font(.system(size:14)).foregroundStyle(TT.muted)}
                if !dish.s("ingredients").isEmpty || !dish.s("allergens").isEmpty {DisclosureGroup("Ingredients & allergens"){if !dish.s("ingredients").isEmpty{Text(dish.s("ingredients"))};if !dish.s("allergens").isEmpty{Text("Allergens: "+dish.s("allergens"))}}.font(.system(size:12)).foregroundStyle(TT.copper)}
                Divider().overlay(TT.line)
                HStack{Text(money(dish.n("price"))).font(.system(size:17,weight:.bold)).foregroundStyle(TT.plum);Spacer();if dish.b("is_available"){Button{Task{await m.change(dish.id,delta:1)}}label:{Label("Add",systemImage:"plus")}.buttonStyle(TTButton(compact:true)).disabled(m.busy)}else{Text(nonempty(dish.s("unavailable_reason"),fallback:"Unavailable")).font(.caption).foregroundStyle(.red)}}
            }.padding(12)
        }.background(TT.paper).clipShape(RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:17).strokeBorder(TT.line)).shadow(color:TT.deep.opacity(0.04),radius:10,y:3)
    }
    var basketBar:some View{
        HStack(spacing:10){
            ZStack(alignment:.topTrailing){Image(systemName:"basket").font(.system(size:24)).foregroundStyle(TT.peach).padding(10).background(.white.opacity(0.10),in:RoundedRectangle(cornerRadius:11));Text(String(m.basketCount)).font(.system(size:10,weight:.bold)).padding(4).foregroundStyle(TT.deep).background(TT.peach,in:Circle()).offset(x:4,y:-3)}
            VStack(alignment:.leading,spacing:3){Text("YOUR ORDER").font(.system(size:8,weight:.bold)).tracking(1.1).foregroundStyle(TT.peach);Text(m.basketCount==0 ? "Your basket is empty":"\(m.basketCount) items in your basket").font(.system(size:12,weight:.bold)).foregroundStyle(TT.ivory);Text(m.basketCount==0 ? "Add something delicious":"Review your order").font(.system(size:10)).foregroundStyle(TT.peach)}
            Spacer()
            VStack(alignment:.trailing,spacing:4){Text(money(m.total)).font(.system(size:18,weight:.bold,design:.serif)).foregroundStyle(TT.ivory);Button{basket=true}label:{Text("Review basket →").font(.system(size:11,weight:.bold)).padding(8).background(TT.peach,in:RoundedRectangle(cornerRadius:8)).foregroundStyle(TT.deep)}.disabled(m.basketCount==0).opacity(m.basketCount==0 ? 0.5:1)}
        }.padding(11).background(TT.deep,in:RoundedRectangle(cornerRadius:15)).padding(.horizontal,12).padding(.vertical,7)
    }
    var basketView:some View {
        NavigationStack{ScrollView{VStack(alignment:.leading,spacing:16){
            if !m.error.isEmpty{notice(m.error,bad:true)}
            if m.tableActive{
                let grouped=Dictionary(grouping:m.cart,by:{$0.s("guest_token")+":"+$0.s("purchaser_name")})
                ForEach(grouped.keys.sorted(),id:\.self){key in
                    let group=grouped[key] ?? []
                    VStack(alignment:.leading,spacing:10){PText(value:group.first?.s("purchaser_name") ?? "Guest",size:22)
                        ForEach(Array(group.enumerated()),id:\.offset){entry in let r=entry.element;HStack{VStack(alignment:.leading){Text(r.s("item_name"));Text(money(r.n("unit_price"))).foregroundStyle(TT.muted).font(.caption)};Spacer();Text("×\(Int(r.n("quantity")))");if r.s("guest_token")==m.saved.guest{Button{Task{await m.change(r.s("menu_item_id"),delta:-1)}}label:{Image(systemName:"minus.circle")};Button{Task{await m.change(r.s("menu_item_id"),delta:1)}}label:{Image(systemName:"plus.circle")}}}}
                        Divider();LabeledContent("Guest subtotal",value:money(group.reduce(0){$0+$1.n("quantity")*$1.n("unit_price")}))
                    }.ttCard()
                }
            }else{ForEach(m.menu.filter{(m.local[$0.id] ?? 0)>0}){r in HStack{Text(r.s("name"));Spacer();Text("×\(m.local[r.id] ?? 0)");Button{Task{await m.change(r.id,delta:-1)}}label:{Image(systemName:"minus.circle")};Button{Task{await m.change(r.id,delta:1)}}label:{Image(systemName:"plus.circle")}}.ttCard()};Picker("How are you ordering?",selection:$kind){Text("Dining in").tag("dine_in");Text("Takeaway").tag("takeaway")}.pickerStyle(.segmented);TextField("Your name (optional)",text:$name).textFieldStyle(.roundedBorder)}
            TextField("Notes for the kitchen (optional)",text:$notes,axis:.vertical).textFieldStyle(.roundedBorder)
            LabeledContent("Grand total",value:money(m.total)).font(.headline)
            if m.tableActive && !m.canSubmit{notice("Only the table host can place the order.")}
            Button(m.adding ? "Add to existing bill":"Place order"){Task{await m.checkout(name:name,notes:notes,type:kind);if !m.saved.order.isEmpty && !m.adding{basket=false}}}.buttonStyle(TTButton()).disabled(m.busy || m.basketCount==0 || (m.tableActive && !m.canSubmit))
        }.padding(16)}.background(TT.ivory).navigationTitle("Review your order").navigationBarTitleDisplayMode(.inline).toolbar{Button("Keep browsing"){basket=false}}}
    }
    var shareView:some View {
        NavigationStack{ScrollView{VStack(alignment:.leading,spacing:15){
            Kicker(value:"Your table");PText(value:"Share this table",size:32)
            Text("Everyone at this table shares one basket. Any guest can add items; when an order is placed, all joined guests open live order tracking.").foregroundStyle(TT.muted)
            VStack(alignment:.leading,spacing:8){HStack{Text("At this table").font(.headline);Spacer();StatusPill(value:"\(m.guests.count) guests")};Text(m.guests.map{$0.s("name")+($0.s("guest_token")==m.saved.guest ? " · You":"")}.joined(separator:"   ·   "))}.ttCard()
            if m.sharing && !m.tableLink.isEmpty{VStack(alignment:.leading,spacing:10){Text("Scan to join this table").font(.headline);QRPicture(code:m.tableLink).frame(width:180,height:180).frame(maxWidth:.infinity);ShareLink(item:m.tableLink){Label("Share table QR link",systemImage:"square.and.arrow.up")}.buttonStyle(TTButton(light:true))}.ttCard()}
            if !m.saved.host.isEmpty{VStack(alignment:.leading,spacing:8){Text("Invite your table guests").font(.headline);Text("Ask guests to scan this QR or the printed table QR, then enter your joining code.").font(.caption).foregroundStyle(TT.muted);Text(m.saved.invite).font(.system(size:32,design:.serif)).tracking(4);if let date=ISO8601DateFormatter().date(from:m.inviteExpiry){Text("Invite expires "+date.formatted(date:.omitted,time:.shortened)).font(.caption).foregroundStyle(TT.muted)};Button("Copy code"){UIPasteboard.general.string=m.saved.invite}.buttonStyle(TTButton(light:true))}.ttCard()
                Toggle("Allow guests to join",isOn:Binding(get:{m.sharing},set:{v in Task{await m.setSharing(v)}})).ttCard()
                VStack(alignment:.leading){Text("Who can place the order?").font(.headline);HStack{Button("Host only"){Task{await m.permission(false)}};Button("Anyone at the table"){Task{await m.permission(true)}}}.buttonStyle(TTButton(light:true))}.ttCard()
            }
        }.padding()}.background(TT.ivory).navigationBarTitleDisplayMode(.inline).toolbar{Button("Close"){share=false}}.task{await m.loadInvite()}}
    }
    var scannerSheet:some View{
        NavigationStack{VStack(alignment:.leading,spacing:16){PText(value:"Scan your table QR",size:30);Text("Point your camera at your table’s QR. The camera stays on this device.").foregroundStyle(TT.muted);Button{scanDialog=false;Task{let allowed=await AVCaptureDevice.requestAccess(for:.video);if allowed && DataScannerViewController.isSupported && DataScannerViewController.isAvailable{try? await Task.sleep(nanoseconds:350_000_000);scan=true}else{m.error="Camera unavailable. Paste your table link."}}}label:{Label("Start camera",systemImage:"camera")}.buttonStyle(TTButton());Text("Or paste your table link").font(.headline);TextField("https://…",text:$link).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never);Button("Open table"){scanDialog=false;Task{await m.inspect(link)}}.buttonStyle(TTButton());Spacer()}.padding().background(TT.ivory).toolbar{Button("Close"){scanDialog=false}}}
    }
    var tracking:some View{
        VStack(alignment:.leading,spacing:12){
            if let o=m.order{
                summaryCard(o)
                progressCard(o)
                VStack(alignment:.leading,spacing:8){PText(value:"Order notifications",size:25);Text(m.notificationsEnabled ? "Notifications enabled while connected to the app." : "Get order and help request updates while the app is connected.").font(.caption).foregroundStyle(TT.muted);if !m.notificationsEnabled{Button("Enable notifications"){Task{await m.enableNotifications()}}.buttonStyle(TTButton(light:true))}}.ttCard()
                if let wifi=m.wifi{wifiCard(wifi)}
                if m.tableActive && !["completed","cancelled"].contains(o.s("status")){helpCard}
                if ["served","completed"].contains(o.s("status")){reviewCard}
            }else{ProgressView("Loading your order…").frame(maxWidth:.infinity).padding(30)}
        }
    }
    func summaryCard(_ o:Row)->some View{
        VStack(alignment:.leading,spacing:14){
            Text(m.saved.tableName.isEmpty ? "Your order":m.saved.tableName).font(.caption).foregroundStyle(TT.muted)
            if m.tableActive{HStack{Text("At this table").font(.subheadline.bold());Spacer();StatusPill(value:"\(m.guests.count) guests")};Text(m.guests.map{$0.s("name")}.joined(separator:" · ")).font(.caption).foregroundStyle(TT.muted)}
            HStack{VStack(alignment:.leading){PText(value:"Order #"+o.s("order_number"),size:36);StatusPill(value:o.s("status"))};Spacer();if m.tableActive && !["completed","cancelled"].contains(o.s("status")){Button("Add to order"){m.adding=true;Task{await m.refresh()}}.buttonStyle(TTButton(compact:true))}}
            if o.s("status")=="cancelled" || (!m.tableActive && (o.s("status")=="completed" || (m.saved.orderType=="takeaway" && o.s("status")=="served"))){Button("Back to home"){m.home()}.buttonStyle(TTButton(light:true))}
            if !m.tableActive && m.saved.orderType=="dine_in" && ["pending","accepted","preparing","ready"].contains(o.s("status")){VStack(alignment:.leading,spacing:8){Text("Arrived at the restaurant?").font(.headline);Button("Find available tables"){Task{await m.findSeats()}}.buttonStyle(TTButton(light:true));ForEach(Array(m.seats.enumerated()),id:\.offset){entry in let seat=entry.element; Button(seat.s("table_name")){Task{await m.seat(seat.s("table_id"))}}.buttonStyle(TTButton(light:true))}}.ttCard()}
            HStack{PText(value:"Order items",size:25);Spacer();Text("Updates automatically").font(.caption).foregroundStyle(TT.muted)}
            let lines=o.rows("order_items").isEmpty ? o.rows("items"):o.rows("order_items")
            ForEach(Array(lines.enumerated()),id:\.offset){entry in let r=entry.element
                VStack(alignment:.leading,spacing:7){HStack{VStack(alignment:.leading){Text("\(Int(r.n("quantity"))) × "+nonempty(r.s("item_name"),fallback:r.s("name"))).font(.system(size:15));Text(r.s("purchaser_name")).font(.caption).foregroundStyle(TT.muted)};Spacer();StatusPill(value:nonempty(r.s("kitchen_status"),fallback:r.s("item_status")))};Divider().overlay(TT.line)}
            }
            LabeledContent("Total so far",value:money(o.n("subtotal"))).font(.headline)
            VStack(alignment:.leading,spacing:8){Text("Payment status: "+title(nonempty(o.s("payment_status"),fallback:"checking"))).font(.subheadline.bold());Button("Download receipt (PDF)"){if let url=receiptPDF(o,brand:m.brandName){pdfURL=url;showPDF=true}}.buttonStyle(TTButton(light:true));if !m.receiptLink.isEmpty{Button("Scan QR code to download your receipt"){showReceiptQR.toggle()}.buttonStyle(TTButton(light:true));if showReceiptQR{QRPicture(code:m.receiptLink).frame(width:175,height:175).frame(maxWidth:.infinity)}}}.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(TT.blush,in:RoundedRectangle(cornerRadius:10))
            if m.tableActive {Button("Invite guests to join"){share=true}.buttonStyle(TTButton(light:true))}
        }.ttCard()
    }
    func progressCard(_ o:Row)->some View{VStack(alignment:.leading,spacing:12){PText(value:"Order progress",size:25);let steps=["pending","accepted","preparing","ready","served"];let active=steps.firstIndex(of:o.s("status")) ?? (o.s("status")=="completed" ? 4:-1)
        ForEach(Array(steps.enumerated()),id:\.offset){entry in HStack(spacing:9){Image(systemName:entry.offset<=active ? "checkmark.circle.fill":"circle").foregroundStyle(entry.offset<=active ? TT.plum:TT.line);Text(title(entry.element)).font(.system(size:14,weight:entry.offset==active ? .bold:.regular));Spacer();if entry.offset==active{StatusPill(value:"Current")}}}
        Text("This page updates automatically. You do not need to refresh.").font(.caption).foregroundStyle(TT.muted)
    }.ttCard()}
    func wifiCard(_ wifi:Row)->some View{VStack(alignment:.leading,spacing:14){HStack{Image(systemName:"wifi").font(.title2).foregroundStyle(TT.copper);VStack(alignment:.leading){PText(value:"Guest Wi-Fi",size:25);Text("Stay connected while you dine.").font(.caption).foregroundStyle(TT.muted)}}
        HStack{VStack(alignment:.leading){Text("Network name").font(.caption).foregroundStyle(TT.muted);Text(wifi.s("ssid")).font(.headline)};Spacer();Button("Copy"){UIPasteboard.general.string=wifi.s("ssid")}.buttonStyle(TTButton(light:true,compact:true))}
        Divider()
        if wifi.s("security") != "nopass"{HStack{VStack(alignment:.leading){Text("Password").font(.caption).foregroundStyle(TT.muted);Text(wifi.s("password")).font(.headline)};Spacer();Button("Copy"){UIPasteboard.general.string=wifi.s("password")}.buttonStyle(TTButton(light:true,compact:true))}}
        Button("Join Wi-Fi"){showWifiHelp.toggle()}.buttonStyle(TTButton())
        if showWifiHelp{notice("Open iPhone Settings → Wi-Fi, select the network above and paste its password, or scan the QR with another phone.")}
        QRPicture(code:wifiCode(wifi)).frame(width:155,height:155).frame(maxWidth:.infinity);Text("Scan using your phone’s camera").font(.caption).foregroundStyle(TT.muted).frame(maxWidth:.infinity)
    }.ttCard()}
    func wifiCode(_ r:Row)->String{func esc(_ s:String)->String{s.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:";",with:"\\;").replacingOccurrences(of:",",with:"\\,").replacingOccurrences(of:":",with:"\\:")};return "WIFI:T:"+r.s("security")+";S:"+esc(r.s("ssid"))+";"+(r.s("security")=="nopass" ? "":"P:"+esc(r.s("password"))+";")+(r.b("hidden") ? "H:true;":"")+";"}
    var helpCard:some View{VStack(alignment:.leading,spacing:13){PText(value:"How can we help?",size:25);Text("Choose what you need. We’ll let you know when a team member is on the way.").font(.caption).foregroundStyle(TT.muted)
        let options=[("assistance","bell","Call a team member"),("water","waterbottle","Request bottled water"),("cutlery","fork.knife","Request cutlery"),("bill","receipt","Request the bill"),("clean_table","sparkles","Clean my table"),("other","ellipsis.bubble","Something else")]
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:8){ForEach(options.indices,id:\.self){index in let option=options[index]; Button{if option.0=="water"{showWater=true}else if option.0=="other"{showOther=true}else{Task{await m.help(option.0)}}}label:{VStack(alignment:.leading,spacing:7){Image(systemName:option.1).font(.system(size:19)).foregroundStyle(TT.copper);Text(option.2).font(.system(size:12,weight:.semibold)).foregroundStyle(TT.plum)}.frame(maxWidth:.infinity,alignment:.leading).padding(11).background(TT.blush,in:RoundedRectangle(cornerRadius:10))}.buttonStyle(.plain).disabled(m.busy)}}
        if m.order?.s("status")=="served"{VStack(alignment:.leading){Text("Leaving now?").font(.headline);Button("We're leaving"){Task{await m.depart()}}.buttonStyle(TTButton(light:true))}.ttCard()}
        DisclosureGroup("Previous requests"){ForEach(m.requests){r in HStack{Text(title(r.s("request_type")));Spacer();StatusPill(value:r.s("status"))}.padding(.vertical,5)}}
    }.ttCard()}
    var waterView:some View{NavigationStack{Form{Section("Bottled water"){Text("The selected water will be added to your existing order bill.");Picker("Water type",selection:$waterType){Text("Still water").tag("Still");Text("Sparkling water").tag("Sparkling")};Picker("Bottle size",selection:$waterSize){Text("330ml").tag("330ml");Text("750ml").tag("750ml")};Text("Price: "+money(waterType=="Still" ? (waterSize=="330ml" ? 2:3.5):(waterSize=="330ml" ? 2.5:4)));Button("Add to bill & request water"){Task{await m.water(waterType,waterSize);showWater=false}}}}.navigationTitle("Bottled water").toolbar{Button("Cancel"){showWater=false}}}}
    var reviewCard:some View{VStack(alignment:.leading,spacing:12){PText(value:"How was your experience?",size:25);Text("Rate the food and service to help us improve.").font(.caption).foregroundStyle(TT.muted);TextField("Email address",text:$reviewEmail).textFieldStyle(.roundedBorder).keyboardType(.emailAddress).textInputAutocapitalization(.never);Picker("Food rating",selection:$foodRating){ForEach(1...5,id:\.self){Text(String($0)).tag($0)}};Picker("Service rating",selection:$serviceRating){ForEach(1...5,id:\.self){Text(String($0)).tag($0)}};TextField("Comments (optional)",text:$reviewComments,axis:.vertical).textFieldStyle(.roundedBorder);Button("Submit feedback"){Task{await m.review(reviewEmail,foodRating,serviceRating,reviewComments)}}.buttonStyle(TTButton())}.ttCard()}
    var endedView:some View{VStack(alignment:.leading,spacing:16){Image(systemName:"checkmark.circle.fill").foregroundStyle(TT.copper).font(.system(size:48));PText(value:"Thank you for visiting "+m.brandName+".",size:35);Text("Your table session has ended.");Button("Back to home"){m.home()}.buttonStyle(TTButton())}.ttCard()}
}
struct PDFKitView:UIViewRepresentable {
    let url:URL
    func makeUIView(context:Context)->PDFView{let view=PDFView();view.autoScales=true;view.document=PDFDocument(url:url);return view}
    func updateUIView(_ view:PDFView,context:Context){}
}

@MainActor final class StaffModel: ObservableObject {
    @Published var member:Row?
    @Published var workspace=""
    @Published var error=""
    @Published var busy=false
    @Published var orders:[Row]=[]
    @Published var tables:[Row]=[]
    @Published var requests:[Row]=[]
    @Published var waiterOrders:[Row]=[]
    @Published var history:[Row]=[]
    @Published var historyDate=Date()
    private let api=API()
        private var userID=""
    private let live=LiveConnection()
    private var watching=true
    private var refreshTask:Task<Void,Never>?
    private var queued=false
    func watch() {
        guard watching,member != nil,let token=api.token else{live.stop();return}
        live.configure(topics:["native-staff-"+userID],token:token,tables:["orders","dining_tables","service_requests","table_sessions","menu_items","menu_categories"]){[weak self] in Task{await self?.refresh()}}
    }
    func stopWatching(){watching=false;live.stop()}
    func resumeWatching(){watching=true;watch()}
    var currentUserID:String{userID}
    var role:String {member?.s("role") ?? ""}
    func allowed(_ key:String)->Bool {
        guard let member,member.b("is_active") else{return false}
        if role=="owner" {return true}
        if role=="manager" {return ["staff","branding","notifications"].contains(key) || member.object("permissions").b(key)}
        return (role=="kitchen" && key=="kitchen") || (role=="waiter" && key=="waiter")
    }
    var workspaces:[String] {
        var result:[String]=[]
        if ["owner","manager"].contains(role){
            for (label,key) in [("Dashboard","dashboard"),("Orders","orders"),("Menu","menu"),("Customer service","requests"),("Reviews","reviews"),("Reports","reports")] where allowed(key){result.append(label)}
            if allowed("orders") || allowed("requests") || allowed("reviews"){result.append("History")}
            result.append("Settings")
        }
        if allowed("kitchen"){result.append("Kitchen")}
        if allowed("waiter"){result.append("Waiter")}
        if allowed("qr"){result.append("QR codes")}
        if allowed("screen"){result.append("Public order screen")}
        return result
    }
    func act(_ work:() async throws -> Void) async {
        guard !busy else{return};busy=true;error="";await refreshTask?.value
        defer{busy=false;watch();if queued{queued=false;Task{await self.refresh()}}}
        do{try await work()}catch{if !wasCancelled(error){self.error=error.localizedDescription}}
    }
    func login(email:String,password:String) async {
        await act {
            let r=try await self.api.request("/auth/v1/token",method:"POST",query:[.init(name:"grant_type",value:"password")],body:["email":email,"password":password]) as? JSON ?? [:]
            let auth=Row(raw:r);let token=auth.s("access_token");let user=auth.object("user").s("id")
            guard !token.isEmpty,!user.isEmpty else{throw APIError("Sign in failed.")}
            self.api.token=token; self.userID=user
            do{try await self.verifyMember();self.workspace=self.role=="kitchen" ? "Kitchen":self.role=="waiter" ? "Waiter":self.workspaces.first ?? "";guard !self.workspace.isEmpty else{throw APIError("No permitted workspace.")};await self.brand();try await self.load()}catch{self.logout();throw error}
        }
    }
    func verifyMember() async throws {
        let m=try await api.select("restaurant_members","role,permissions,is_active",[("restaurant_id","eq."+rid),("user_id","eq."+userID)])
        guard let row=m.first,row.b("is_active"),["owner","manager","kitchen","waiter"].contains(row.s("role")) else {logout();throw APIError("This account has no active restaurant access.")}
        member=row
        if !workspace.isEmpty && !workspaces.contains(workspace){workspace=workspaces.first ?? "";orders=[];tables=[];requests=[];waiterOrders=[]}
    }
    func logout(){live.stop();api.token=nil;member=nil;workspace="";orders=[];tables=[];requests=[];waiterOrders=[];history=[];userID=""}
    func refresh() async {
        guard member != nil else{return}
        if busy {queued=true;return}
        if let task=refreshTask {queued=true;await task.value;return}
        let task=Task{[weak self] in
            guard let self else{return}
            repeat {
                self.queued=false
                do{try await self.verifyMember();try await self.load();self.error=""}catch{if !wasCancelled(error){self.error=error.localizedDescription}}
            }while self.queued && !self.busy && self.member != nil
            self.refreshTask=nil
        }
        refreshTask=task;await task.value
    }
    func bounds(_ date:Date)->[(String,String)] {
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"Europe/London") ?? .current
        let start=cal.startOfDay(for:date),end=cal.date(byAdding:.day,value:1,to:start) ?? date
        let iso=ISO8601DateFormatter()
        return [("created_at","gte."+iso.string(from:start)),("created_at","lt."+iso.string(from:end))]
    }
    let fields="id,order_number,status,payment_status,order_type,subtotal,customer_name,customer_notes,created_at,table_id,session_locked_at,table_name_snapshot,dining_tables(table_name),order_items(item_name,quantity,item_notes,item_status,kitchen_status,unit_price,line_total,id,purchaser_name)"
    func load() async throws {
        guard workspaces.contains(workspace) else{return}
        switch workspace {
        case "Dashboard","Orders","Customer service","Public order screen":
            if allowed("dashboard") || allowed("orders") || allowed("screen") {
                tables=try await api.select("dining_tables","id,table_name,availability_status,is_active,qr_token",[("restaurant_id","eq."+rid),("is_active","eq.true"),("order","table_name.asc")])
                orders=try await api.select("orders",fields,[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","150")]+bounds(Date()))
                if workspace=="Dashboard"{activeSessions=(try? await api.select("table_sessions","id,table_id,order_id",[("restaurant_id","eq."+rid),("status","eq.active"),("expires_at","gt."+ISO8601DateFormatter().string(from:Date()))])) ?? []}
            }
            if allowed("requests") {requests=try await api.select("service_requests","id,request_type,message,status,table_id,order_id,table_name_snapshot,dining_tables(table_name),created_at",[("restaurant_id","eq."+rid),("status","in.(open,acknowledged,accepted)"),("order","created_at.asc")]+bounds(Date()))}
        case "Menu":try await selectMenu()
        case "Reviews":try await selectReviews()
        case "Reports":try await selectReport()
        case "Settings":try await selectSettings()
        case "QR codes":tables=try await api.select("dining_tables","id,table_name,qr_token,is_active",[("restaurant_id","eq."+rid),("is_active","eq.true"),("order","table_name.asc")])
        case "Kitchen":
            orders=try await api.select("orders",fields,[("restaurant_id","eq."+rid),("status","in.(accepted,preparing,ready,served)"),("session_locked_at","is.null"),("order","created_at.asc"),("limit","150")]+bounds(Date()))
        case "Waiter":
            let r=Row(raw:(try await api.rpc("get_waiter_board",["p_restaurant_id":rid,"p_include_earlier":false])) as? JSON ?? [:]);waiterOrders=r.rows("orders");requests=r.rows("requests")
        default:break
        }
    }
    func tableName(_ o:Row)->String {nonempty(o.object("dining_tables").s("table_name"),fallback:nonempty(o.s("table_name_snapshot"),fallback:"Unassigned"))}
    func lane(_ o:Row,_ l:String)->[Row] {
        if locked(o) || o.s("status")=="pending"{return []}
        let fallback=["preparing":"preparing","ready":"ready","served":"served"][o.s("status")] ?? "queued"
        return o.rows("order_items").filter{$0.s("item_status")=="accepted" && nonempty($0.s("kitchen_status"),fallback:fallback)==l}
    }
    func locked(_ o:Row)->Bool{!o.s("session_locked_at").isEmpty || ["cancelled","completed"].contains(o.s("status"))}
    func advance(_ o:Row,_ lane:String,_ items:[Row]) async {await act{
        guard self.allowed("kitchen") || self.allowed("waiter") || self.allowed("orders"), !self.locked(o), !items.isEmpty else{throw APIError("Not permitted.")}
        let result=try await self.api.rpc("advance_kitchen_items",["p_order_id":o.id,"p_from":lane,"p_item_ids":items.map(\.id)])
        if let a=result as? [JSON], a.isEmpty{throw APIError("Order changed. Refresh and try again.")};try await self.load()
    }}
    func updateOrder(_ o:Row,_ key:String,_ value:String) async {await act{
        guard self.allowed("orders"),!self.locked(o),["status","payment_status"].contains(key) else{throw APIError("Not permitted.")}
        try await self.api.patch("orders",id:o.id,[key:value]);try await self.load()
    }}
    func item(_ o:Row,_ i:Row,_ status:String) async {await act{
        guard self.allowed("orders"),!self.locked(o) else{throw APIError("Not permitted.")}
        try await self.api.rpc("manage_order_item_status",["p_item_id":i.id,"p_status":status]);try await self.load()
    }}
    func claim(_ o:Row,release:Bool) async {await act{
        guard self.allowed("waiter") else{throw APIError("Not permitted.")};try await self.api.rpc("claim_ready_order",["p_order_id":o.id,"p_release":release]);try await self.load()
    }}
    func resolve(_ r:Row,_ status:String) async {await act{
        guard self.allowed("waiter") || self.allowed("requests") else{throw APIError("Not permitted.")}
        if self.workspace=="Waiter" { _ = try await self.api.rpc("resolve_waiter_request",["p_request_id":r.id,"p_status":status]) } else { try await self.api.patch("service_requests",id:r.id,["status":status,"updated_at":ISO8601DateFormatter().string(from:Date())]) };try await self.load()
    }}
    func reset(_ t:Row) async {await act{
        guard self.allowed("tables") || self.allowed("dashboard") else{throw APIError("Not permitted.")}
        try await self.api.rpc("reset_table_for_next_customer",["p_table_id":t.id]);try await self.load()
    }}
    @Published var brandName="Table & Thyme"
    @Published var brandLogo=""
    @Published var menuItems:[Row]=[]
    @Published var categories:[Row]=[]
    @Published var reviews:[Row]=[]
    @Published var historyRequests:[Row]=[]
    @Published var staffMembers:[Row]=[]
    @Published var wifiSetting:Row?
    @Published var retention="30"
    @Published var report:Row?
    @Published var activeSessions:[Row]=[]
    @Published var settingsPanel="Staff & access"
    @Published var page=0
    @Published var pageSearch=""
    var permissionsList:[String]{["dashboard","orders","menu","requests","reviews","reports","tables","retention","wifi","staff","branding","notifications","kitchen","waiter","qr","screen"]}
    var settingsPanels:[String]{[("Tables","tables"),("Request retention","retention"),("Guest Wi-Fi","wifi"),("Staff & access","staff"),("Branding","branding")].filter{allowed($0.1)}.map{$0.0}}
    func brand() async {if let b=(try? await api.select("restaurants","name,logo_url",[("id","eq."+rid),("limit","1")]))?.first {brandName=nonempty(b.s("name"),fallback:"Table & Thyme");brandLogo=b.s("logo_url")}}
    func selectMenu() async throws {
        guard allowed("menu") else{return}
        menuItems=try await api.select("menu_items","*",[("restaurant_id","eq."+rid),("order","sort_order.asc")])
        categories=try await api.select("menu_categories","*",[("restaurant_id","eq."+rid),("order","sort_order.asc")])
    }
    func selectReviews() async throws {guard allowed("reviews") else{return};reviews=try await api.select("customer_reviews","*,orders(order_number,table_name_snapshot,dining_tables(table_name))",[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","20"),("offset",String(page*20))]+bounds(Date()))}
    func selectReport(_ period:String="day") async throws{
        guard allowed("reports") else{return}
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(identifier:"Europe/London") ?? .current
        let unit:Calendar.Component=period=="year" ? .year:period=="month" ? .month:period=="week" ? .weekOfYear:.day
        guard let interval=cal.dateInterval(of:unit,for:Date()) else{return}
        let iso=ISO8601DateFormatter()
        report=Row(raw:(try await api.rpc("restaurant_report_summary",["p_restaurant_id":rid,"p_from":iso.string(from:interval.start),"p_to":iso.string(from:interval.end),"p_period":period])) as? JSON ?? [:])
    }
    func reportPeriod(_ period:String) async{await act{try await self.selectReport(period)}}
    func selectSettings() async throws{
        guard ["owner","manager"].contains(role) else{return}
        if !settingsPanels.contains(settingsPanel){settingsPanel=settingsPanels.first ?? ""}
        switch settingsPanel{
        case "Staff & access":staffMembers=rows(try await api.rpc("list_restaurant_staff",["p_restaurant_id":rid]))
        case "Tables":tables=try await api.select("dining_tables","*",[("restaurant_id","eq."+rid),("order","table_name.asc")]);activeSessions=try await api.select("table_sessions","id,table_id,order_id",[("restaurant_id","eq."+rid),("status","eq.active")])
        case "Guest Wi-Fi":wifiSetting=try await api.select("restaurant_guest_wifi","enabled,ssid,security,password,hidden",[("restaurant_id","eq."+rid)]).first
        case "Request retention":let r=try await api.select("restaurant_settings","past_request_retention_days",[("restaurant_id","eq."+rid)]).first;retention=r == nil ? "30":nonempty(r?.s("past_request_retention_days") ?? "",fallback:"keep")
        case "Branding":await brand()
        default:break
        }
    }
    func upsert(_ table:String,_ values:JSON) async throws{
        var body=values;body["restaurant_id"]=rid;body["updated_at"]=ISO8601DateFormatter().string(from:Date())
        _ = try await api.request("/rest/v1/"+table,method:"POST",query:[.init(name:"on_conflict",value:"restaurant_id")],body:body,prefer:"resolution=merge-duplicates,return=representation")
    }
    func saveWifi(_ enabled:Bool,_ ssid:String,_ security:String,_ password:String,_ hidden:Bool) async {await act{guard self.allowed("wifi") else{throw APIError("Not permitted.")};guard !enabled || (!ssid.isEmpty && (security=="nopass" || password.count>=8)) else{throw APIError("Enter a valid network and password.")};try await self.upsert("restaurant_guest_wifi",["enabled":enabled,"ssid":ssid,"security":security,"password":security=="nopass" ? "":password,"hidden":hidden]);try await self.selectSettings()}}
    func saveRetention(_ value:String) async {await act{guard self.allowed("retention") else{throw APIError("Not permitted.")};try await self.upsert("restaurant_settings",["past_request_retention_days":value=="keep" ? NSNull() as Any:Int(value) as Any]);try await self.selectSettings()}}
    func addTable(_ name:String) async {await act{guard self.allowed("tables"),!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw APIError("Enter a table name.")};_ = try await self.api.request("/rest/v1/dining_tables",method:"POST",body:["restaurant_id":rid,"table_name":name]);try await self.selectSettings()}}
    func tableStatus(_ table:Row,_ status:String,_ reason:String="") async {await act{guard self.allowed("tables") || self.allowed("dashboard") else{throw APIError("Not permitted.")};_ = try await self.api.rpc("set_table_availability",["p_table_id":table.id,"p_status":status,"p_reason":nullable(reason)]);try await self.load()}}
    func deleteTable(_ table:Row) async{await act{guard self.allowed("tables"),!self.activeSessions.contains(where:{$0.s("table_id")==table.id}) else{throw APIError("End the active table session first.")};let result=try await self.api.request("/rest/v1/dining_tables",method:"DELETE",query:[.init(name:"id",value:"eq."+table.id),.init(name:"restaurant_id",value:"eq."+rid)]);guard !rows(result).isEmpty else{throw APIError("Table deletion not permitted.")};try await self.selectSettings()}}
    func saveStaff(_ target:Row,_ newRole:String,_ perms:[String:Bool]) async{await act{guard self.allowed("staff"),target.s("role") != "owner",target.s("user_id") != self.userID,(self.role=="owner" || (self.role=="manager" && target.s("role")=="manager" && newRole=="manager")) else{throw APIError("Not permitted.")};let safe=perms.filter{self.role=="owner" || self.allowed($0.key)};_ = try await self.api.rpc("update_staff_access",["p_restaurant_id":rid,"p_user_id":target.s("user_id"),"p_role":newRole,"p_permissions":safe]);try await self.selectSettings()}}
    func staffCreate(_ email:String,_ password:String,_ role:String) async{await act{guard self.role=="owner" else{throw APIError("Only an owner may create staff accounts.")};let r=try await self.api.request("/functions/v1/owner-create-staff",method:"POST",body:["restaurant_id":rid,"email":email,"password":password,"role":role]) as? JSON ?? [:];if let error=r["error"] as? String{throw APIError(error)};try await self.selectSettings()}}
    func editCategory(_ name:String) async{await act{guard self.allowed("menu"),!name.isEmpty else{throw APIError("Enter a category name.")};_ = try await self.api.request("/rest/v1/menu_categories",method:"POST",body:["restaurant_id":rid,"name":name]);try await self.selectMenu()}}
    func toggleCategory(_ row:Row) async{await act{guard self.allowed("menu") else{return};try await self.api.patch("menu_categories",id:row.id,["is_active":!row.b("is_active")]);try await self.selectMenu()}}
    func saveDish(_ id:String,_ name:String,_ category:String,_ price:String,_ description:String,_ ingredients:String,_ allergens:String,_ image:String) async{await act{
        guard self.allowed("menu"),!name.isEmpty,!category.isEmpty,let p=Double(price),p>=0 else{throw APIError("Enter a name, category and price.")}
        var body:JSON=["name":name,"category_id":category,"price":p,"description":description,"ingredients":ingredients,"allergens":allergens.split(separator:",").map{String($0).trimmingCharacters(in:.whitespacesAndNewlines)},"image_url":nullable(image)]
        if id.isEmpty{body["restaurant_id"]=rid;_ = try await self.api.request("/rest/v1/menu_items",method:"POST",body:body)}else{try await self.api.patch("menu_items",id:id,body)};try await self.selectMenu()
    }}
    func toggleDish(_ row:Row,_ reason:String) async{await act{guard self.allowed("menu") else{return};try await self.api.patch("menu_items",id:row.id,["is_available":!row.b("is_available"),"unavailable_reason":row.b("is_available") ? nullable(reason):NSNull()]);try await self.selectMenu()}}
    func assign(_ o:Row,_ table:String) async {await act{guard self.allowed("orders"),!self.locked(o) else{return};_ = try await self.api.rpc("assign_order_to_table",["p_order_id":o.id,"p_table_id":table]);try await self.load()}}
    func saveBrand(_ name:String) async{await act{guard self.allowed("branding"),!name.isEmpty else{return};let current=try await self.api.select("restaurants","logo_url,favicon_url",[("id","eq."+rid)]).first;_ = try await self.api.rpc("update_restaurant_branding",["p_restaurant_id":rid,"p_name":name,"p_logo_url":nullable(current?.s("logo_url") ?? ""),"p_favicon_url":nullable(current?.s("favicon_url") ?? "")]);await self.brand()}}
    func passwordReset(_ email:String) async{await act{guard !email.isEmpty else{throw APIError("Enter your email address.")};_ = try await self.api.request("/auth/v1/recover",method:"POST",body:["email":email]);self.error="If your account exists, a password reset link has been sent."}}
    func qrLink(_ t:Row)->String{var c=URLComponents(string:"https://ahmiiraj123.github.io/Restaurants/")!;c.queryItems=t.s("qr_token").isEmpty ? [.init(name:"mode",value:"tableless")]:[.init(name:"table",value:t.s("qr_token"))];return c.url?.absoluteString ?? ""}
    func historyLoad() async {await act{
        guard self.allowed("orders") || self.allowed("requests") || self.allowed("reviews") else{throw APIError("Not permitted.")}
        if self.allowed("requests"){self.historyRequests=try await self.api.select("service_requests","id,request_type,message,status,table_id,order_id,table_name_snapshot,dining_tables(table_name),created_at",[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","100")]+self.bounds(self.historyDate))};if self.allowed("orders"){self.history=try await self.api.select("orders",self.fields,[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","100")]+self.bounds(self.historyDate))}
    }}
}
struct StaffRoot:View {
    @StateObject private var m=StaffModel()
    @State private var email=""
    @State private var password=""
    @State private var lane="queued"
    @State private var confirm:Row?
    @State private var deleteConfirm:Row?
    @State private var selectedTable=""
    @State private var navOpen=false
    @State private var orderSearch=""
    @State private var categoryName=""
    @State private var tableName=""
    @State private var sheetDish=false
    @State private var editingDish:Row?
    @State private var editingStaff:Row?
    @State private var staffAdd=false
    @State private var staffEmail=""
    @State private var staffPassword=""
    @State private var staffRole="waiter"
    @State private var retentionDraft="30"
    @State private var wifiEnabled=false
    @State private var wifiSSID=""
    @State private var wifiPassword=""
    @State private var wifiSecurity="WPA"
    @State private var wifiHidden=false
    @State private var brandDraft=""
    @State private var reportPeriod="day"
    @State private var qrValue=""
    @State private var qrSheet=false
    @State private var tableReason=""
    @State private var unavailableTable:Row?
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack{
            VStack(spacing:0){
                if m.member != nil {staffHeader}
                if m.busy {ProgressView().tint(TT.blue).padding(3)}
                if m.member==nil{loginView}
                else{
                    ZStack(alignment:.topLeading){
                        ScrollView{VStack(alignment:.leading,spacing:15){
                            if !m.error.isEmpty{Text(m.error).font(.subheadline).foregroundStyle(.red).ttCard(staff:true)}
                            workspaceContent
                        }.padding(16)}.refreshable{await m.refresh()}
                        if navOpen{Color.black.opacity(0.24).ignoresSafeArea().onTapGesture{withAnimation{navOpen=false}};sidebar.transition(.move(edge:.leading))}
                    }
                }
            }.background(TT.staffBG).foregroundStyle(TT.staffText).toolbar(.hidden,for:.navigationBar).preferredColorScheme(.light)
            .onChange(of:phase){p in if p == .active{m.resumeWatching();Task{await m.refresh()}}else{m.stopWatching()}}
            .task{while !Task.isCancelled{do{try await Task.sleep(nanoseconds:5_000_000_000)}catch{break};if phase == .active && ["Dashboard","Orders","Kitchen","Waiter","Customer service","Public order screen"].contains(m.workspace){await m.refresh()}}}
            .confirmationDialog("End this table session?",isPresented:Binding(get:{confirm != nil},set:{if !$0{confirm=nil}}),titleVisibility:.visible){Button("End session",role:.destructive){if let r=confirm{Task{await m.reset(r)}};confirm=nil};Button("Cancel",role:.cancel){confirm=nil}}
            .confirmationDialog("Permanently remove this table?",isPresented:Binding(get:{deleteConfirm != nil},set:{if !$0{deleteConfirm=nil}}),titleVisibility:.visible){Button("Remove table",role:.destructive){if let t=deleteConfirm{Task{await m.deleteTable(t)}};deleteConfirm=nil};Button("Cancel",role:.cancel){deleteConfirm=nil}}
            .sheet(isPresented:$sheetDish){DishEditor(model:m,dish:editingDish)}
            .sheet(item:$editingStaff){row in StaffAccessEditor(model:m,row:row)}
            .sheet(isPresented:$staffAdd){NavigationStack{Form{TextField("Email",text:$staffEmail).textInputAutocapitalization(.never).keyboardType(.emailAddress);SecureField("Temporary password",text:$staffPassword);Picker("Role",selection:$staffRole){ForEach(["waiter","kitchen","manager","owner"],id:\.self){Text(title($0)).tag($0)}};Button("Create staff account"){Task{await m.staffCreate(staffEmail,staffPassword,staffRole);staffAdd=false}}}.navigationTitle("Add new staff member").toolbar{Button("Cancel"){staffAdd=false}}}}
            .sheet(isPresented:$qrSheet){NavigationStack{VStack{QRPicture(code:qrValue).frame(width:220,height:220);ShareLink(item:qrValue);Button("Print QR code"){printQR(qrValue)}}.navigationTitle("QR code").toolbar{Button("Close"){qrSheet=false}}}}
            .alert("Why is this table unavailable?",isPresented:Binding(get:{unavailableTable != nil},set:{if !$0{unavailableTable=nil}})){TextField("Enter reason",text:$tableReason);Button("Confirm"){if let t=unavailableTable{Task{await m.tableStatus(t,"unavailable",tableReason)}};unavailableTable=nil};Button("Cancel",role:.cancel){unavailableTable=nil}}
        }.tint(TT.blue)
    }
    var staffHeader:some View{
        VStack(alignment:.leading,spacing:6){
            HStack(spacing:10){Button{withAnimation(.easeInOut(duration:0.2)){navOpen.toggle()}}label:{Image(systemName:"line.3.horizontal").font(.system(size:20,weight:.semibold)).foregroundStyle(.white)};BrandMark(logo:m.brandLogo,staff:true);Text(m.brandName).font(.system(size:20,weight:.bold)).foregroundStyle(.white);Spacer();Button("Sign out"){m.logout();navOpen=false}.font(.system(size:12,weight:.semibold)).padding(8).background(Color(hex:0xedf1fa),in:RoundedRectangle(cornerRadius:8)).foregroundStyle(TT.navy)}
            HStack{Text(m.workspace=="Dashboard" ? "Restaurant operations":m.workspace).font(.caption).foregroundStyle(Color(hex:0xc1cbe1));Spacer();HStack(spacing:5){Circle().fill(.green).frame(width:7,height:7);Text("Live · "+title(m.role)).font(.caption.bold())}.foregroundStyle(.white)}
            Text("Last updated: "+TT.update).font(.system(size:10)).foregroundStyle(Color(hex:0xc1cbe1))
        }.padding(12).background(TT.navy)
    }
    var loginView:some View{
        ScrollView{VStack(alignment:.leading,spacing:16){HStack{BrandMark(logo:"",staff:true);Text(m.brandName).font(.title2.bold())};Text("Staff sign in").font(.title.bold());Text("Sign in with your restaurant team account.").foregroundStyle(TT.staffMuted);TextField("Email",text:$email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).textFieldStyle(.roundedBorder);SecureField("Password",text:$password).textContentType(.password).textFieldStyle(.roundedBorder);Button("Sign in"){Task{await m.login(email:email,password:password);password=""}}.buttonStyle(TTButton(staff:true)).disabled(m.busy);Button("Forgot password?"){Task{await m.passwordReset(email)}}.buttonStyle(TTButton(light:true,staff:true));if !m.error.isEmpty{Text(m.error).font(.caption).foregroundStyle(.red)}}.ttCard(staff:true).padding(20)}
    }
    func navIcon(_ name:String)->String{["Dashboard":"house","Orders":"list.bullet.rectangle","Menu":"book","Customer service":"bell","Reviews":"star","Reports":"chart.bar","History":"clock.arrow.circlepath","Settings":"gearshape","Kitchen":"fork.knife","Waiter":"person","QR codes":"qrcode","Public order screen":"tv"][name] ?? "square.grid.2x2"}
    var sidebar:some View{
        ScrollView{VStack(alignment:.leading,spacing:6){ForEach(m.workspaces,id:\.self){workspace in Button{m.workspace=workspace;m.page=0;selectedTable="";navOpen=false;Task{await m.refresh();syncSettings()}}label:{HStack(spacing:12){Image(systemName:navIcon(workspace)).frame(width:22);Text(workspace).font(.system(size:14,weight:.semibold));Spacer()}.padding(12).foregroundStyle(workspace==m.workspace ? TT.blue:TT.staffText).background(workspace==m.workspace ? Color(hex:0xe8edfb):Color.clear,in:RoundedRectangle(cornerRadius:8))}.buttonStyle(.plain)}}.padding(12)}.frame(width:244).background(.white).shadow(color:.black.opacity(0.12),radius:10)
    }
    @ViewBuilder var workspaceContent:some View {
        switch m.workspace{
        case "Dashboard":management
        case "Orders":ordersView
        case "Menu":menuEditor
        case "Customer service":requestsView
        case "Reviews":reviewsView
        case "Reports":reportsView
        case "Kitchen":kitchen
        case "Waiter":waiter
        case "History":history
        case "Settings":settingsView
        case "QR codes":qrView
        case "Public order screen":publicScreen
        default:Text("No permitted workspace.")
        }
    }
    var management:some View {
        VStack(alignment:.leading,spacing:14){
            Text("Floor overview").font(.title.bold())
            Text("Today’s service").font(.subheadline).foregroundStyle(TT.staffMuted)
            staffStats
            Text("Restaurant tables").font(.title2.bold())
            LazyVGrid(columns:[GridItem(.adaptive(minimum:140))],spacing:10){
                ForEach(m.tables){t in
                    let os=m.orders.filter{$0.s("table_id")==t.id && !m.locked($0)}
                    let alerts=m.requests.filter{$0.s("table_id")==t.id}
                    Button{selectedTable=selectedTable==t.id ? "":t.id}label:{
                        VStack(alignment:.leading,spacing:7){
                            Text(t.s("table_name")).font(.headline)
                            StatusPill(value:os.isEmpty && !m.activeSessions.contains(where:{$0.s("table_id")==t.id}) ? (t.s("availability_status")=="available" ? "Idle":nonempty(t.s("availability_status"),fallback:"idle")):"busy",staff:true)
                            if !os.isEmpty{Text("\(os.count) active order(s)").font(.caption)}
                            if !alerts.isEmpty{Label("\(alerts.count) requests",systemImage:"bell.fill").font(.caption).foregroundStyle(.orange)}
                        }.frame(maxWidth:.infinity,alignment:.leading).padding().background(os.contains{$0.s("status")=="pending"} || !alerts.isEmpty ? Color(hex:0xfff8ed):Color.white,in:RoundedRectangle(cornerRadius:13)).overlay(RoundedRectangle(cornerRadius:13).strokeBorder(!alerts.isEmpty || os.contains{$0.s("status")=="pending"} ? Color.orange:TT.staffLine,lineWidth:1.5))
                    }.buttonStyle(.plain)
                }
            }
            if let t=m.tables.first(where:{$0.id==selectedTable}),m.allowed("tables") || m.allowed("dashboard"){Button("Ready for next customer"){confirm=t}.buttonStyle(TTButton(light:true,staff:true))}
            Text("Today's orders").font(.title2.bold())
            ForEach(m.orders.filter{selectedTable.isEmpty || $0.s("table_id")==selectedTable}){o in orderCard(o,manage:m.allowed("orders"))}
            if m.allowed("requests"){Text("Requests").font(.title2.bold());ForEach(m.requests){requestCard($0)}}
        }
    }
    func orderCard(_ o:Row,manage:Bool)->some View {
        VStack(alignment:.leading,spacing:10){
            HStack{Text("#"+o.s("order_number")+" · "+m.tableName(o)).font(.headline);Spacer();StatusPill(value:o.s("status"),staff:true)}
            if !o.s("customer_notes").isEmpty{Text(o.s("customer_notes")).font(.caption)}
            ForEach(o.rows("order_items")){i in
                VStack(alignment:.leading,spacing:5){HStack{Text("\(Int(i.n("quantity"))) × "+i.s("item_name"));Spacer();StatusPill(value:i.s("item_status"),staff:true)}
                    if manage && !m.locked(o) && i.s("item_status")=="pending" {HStack{Button("Accept"){Task{await m.item(o,i,"accepted")}};Button("Reject",role:.destructive){Task{await m.item(o,i,"rejected")}}}.buttonStyle(TTButton(light:true,staff:true))}
                }
            }
            LabeledContent("Total",value:money(o.n("subtotal")))
            if manage && !m.locked(o) {
                if o.s("table_id").isEmpty && o.s("order_type")=="dine_in"{Menu("Assign available table"){ForEach(m.tables.filter{$0.s("availability_status")=="available"}){t in Button(t.s("table_name")){Task{await m.assign(o,t.id)}}}}}
                if o.s("status")=="pending"{HStack{Button("Accept order"){Task{await m.updateOrder(o,"status","accepted")}};Button("Reject order",role:.destructive){Task{await m.updateOrder(o,"status","cancelled")}}}.buttonStyle(TTButton(light:true,staff:true))}
                Menu("Order status"){ForEach(["accepted","preparing","ready","served","cancelled"],id:\.self){status in Button(title(status)){Task{await m.updateOrder(o,"status",status)}}}}
                Menu("Payment: "+title(o.s("payment_status"))){Button("Paid"){Task{await m.updateOrder(o,"payment_status","paid")}};Button("Unpaid"){Task{await m.updateOrder(o,"payment_status","unpaid")}}}
            }else if m.locked(o){Label("Locked",systemImage:"lock").font(.caption)}
            Button("Print receipt"){if let url=receiptPDF(o,brand:m.brandName){let c=UIPrintInteractionController.shared;c.printingItem=url;c.present(animated:true)}}.buttonStyle(TTButton(light:true,staff:true,compact:true))
        }.ttCard(staff:true)
    }
    var kitchen:some View {
        VStack(alignment:.leading,spacing:14){
            Picker("Kitchen lane",selection:$lane){Text("To prepare").tag("queued");Text("Preparing").tag("preparing");Text("Ready").tag("ready")}.pickerStyle(.segmented)
            let tickets=m.orders.filter{!m.lane($0,lane).isEmpty}
            if tickets.isEmpty{Text("No tickets").foregroundStyle(.secondary)}
            ForEach(tickets){o in
                let items=m.lane(o,lane)
                VStack(alignment:.leading,spacing:10){
                    Text("#"+o.s("order_number")+" · "+m.tableName(o)).font(.headline)
                    ForEach(items){i in Text("\(Int(i.n("quantity"))) × "+i.s("item_name"));if !i.s("item_notes").isEmpty{Text(i.s("item_notes")).font(.caption)}}
                    Button(lane=="queued" ? "Start preparing":lane=="preparing" ? "Mark ready":"Mark served"){Task{await m.advance(o,lane,items)}}.buttonStyle(TTButton(staff:true)).disabled(m.busy || (lane=="ready" && o.s("table_id").isEmpty && o.s("order_type") != "takeaway"))
                }.ttCard(staff:true)
            }
        }
    }
    var waiter:some View {
        VStack(alignment:.leading,spacing:14){
            Text("Ready to serve").font(.title2.bold())
            if m.waiterOrders.isEmpty{Text("No orders ready.").foregroundStyle(.secondary)}
            ForEach(m.waiterOrders){o in VStack(alignment:.leading,spacing:8){
                Text("#"+o.s("order_number")+" · "+o.s("table_name")).font(.headline)
                ForEach(o.rows("items")){i in Text("\(Int(i.n("quantity"))) × "+i.s("item_name"))}
                if o.s("claim")=="mine"{HStack{Button("Mark served"){Task{await m.advance(o,"ready",o.rows("items"))}};Button("Release"){Task{await m.claim(o,release:true)}}}.buttonStyle(TTButton(light:true,staff:true))}
                else if o.s("claim")=="other"{Text("Taken by another waiter").foregroundStyle(.secondary)}
                else{Button("Take order"){Task{await m.claim(o,release:false)}}.buttonStyle(TTButton(staff:true))}
            }.ttCard(staff:true)}
            Text("Incoming requests").font(.title2.bold());if m.requests.isEmpty{Text("No incoming requests.").foregroundStyle(.secondary)};ForEach(m.requests){requestCard($0)}
        }
    }
    func requestCard(_ r:Row)->some View {
        VStack(alignment:.leading,spacing:8){
            HStack{Text(title(r.s("request_type"))).font(.headline);Spacer();StatusPill(value:r.s("status"),staff:true)}
            Text(nonempty(r.s("table_name"),fallback:r.object("dining_tables").s("table_name")));Text(r.s("message"))
            HStack{if r.s("status")=="open"{Button("Help is on the way"){Task{await m.resolve(r,"acknowledged")}}};Button("Resolve"){Task{await m.resolve(r,"completed")}}}.buttonStyle(TTButton(light:true,staff:true))
        }.ttCard(staff:true)
    }
    var history:some View {VStack(alignment:.leading,spacing:12){DatePicker("Date",selection:$m.historyDate,displayedComponents:.date);Button("Load past data"){Task{await m.historyLoad()}}.buttonStyle(TTButton(staff:true));ForEach(m.history){orderCard($0,manage:false)};ForEach(m.historyRequests){r in HStack{Text(title(r.s("request_type")));Spacer();StatusPill(value:r.s("status"),staff:true)}.ttCard(staff:true)}}}
    var staffStats:some View{
        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:10){
            let stats=[("Tables",m.tables.count),("Busy",Set(m.orders.filter{!m.locked($0)}.map{$0.s("table_id")}.filter{!$0.isEmpty}).count),("Pending orders",m.orders.filter{$0.s("status")=="pending"}.count),("Open requests",m.requests.count)]
            ForEach(stats.indices,id:\.self){i in VStack(alignment:.leading,spacing:7){Text(stats[i].0).font(.caption).foregroundStyle(TT.staffMuted);Text(String(stats[i].1)).font(.system(size:28,weight:.bold))}.ttCard(staff:true)}
        }
    }
    var ordersView:some View{VStack(alignment:.leading,spacing:12){Text("Orders").font(.title.bold());Button("Load past orders"){m.workspace="History"}.buttonStyle(TTButton(light:true,staff:true));TextField("Order number or customer name…",text:$orderSearch).textFieldStyle(.roundedBorder);ForEach(m.orders.filter{orderSearch.isEmpty || ($0.s("order_number")+" "+$0.s("customer_name")).localizedCaseInsensitiveContains(orderSearch)}){orderCard($0,manage:m.allowed("orders"))}}}
    var requestsView:some View{VStack(alignment:.leading,spacing:12){Text("Active requests").font(.title.bold());Text("Open, acknowledged and accepted · grouped by order").font(.caption).foregroundStyle(TT.staffMuted);TextField("Order, table, request or message",text:$orderSearch).textFieldStyle(.roundedBorder);ForEach(m.requests.filter{orderSearch.isEmpty || ($0.s("request_type")+" "+$0.s("message")+" "+$0.s("table_name_snapshot")).localizedCaseInsensitiveContains(orderSearch)}){requestCard($0)}}}
    var menuEditor:some View{VStack(alignment:.leading,spacing:14){Text("Menu editor").font(.title.bold());Text("Edits appear on the customer menu live.").font(.caption).foregroundStyle(TT.staffMuted);Button("＋ Add new item"){editingDish=nil;sheetDish=true}.buttonStyle(TTButton(staff:true));HStack{TextField("New category name",text:$categoryName).textFieldStyle(.roundedBorder);Button("Add category"){Task{await m.editCategory(categoryName);categoryName=""}}.buttonStyle(TTButton(staff:true,compact:true))};Text("Saved categories").font(.headline);ForEach(m.categories){c in HStack{Text(c.s("name"));Spacer();Button(c.b("is_active") ? "Hide":"Show"){Task{await m.toggleCategory(c)}}.buttonStyle(TTButton(light:true,staff:true,compact:true))}.ttCard(staff:true)};Text("Existing menu items").font(.headline);ForEach(m.menuItems){dish in VStack(alignment:.leading,spacing:9){HStack{Text(dish.s("name")).font(.headline);Spacer();Text(money(dish.n("price"))).bold()};if let image=decodeImage(dish.s("image_url")){Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:140)};Text(dish.s("description")).font(.caption).foregroundStyle(TT.staffMuted);HStack{Button("Edit"){editingDish=dish;sheetDish=true};Button(dish.b("is_available") ? "Mark unavailable":"Make available"){Task{await m.toggleDish(dish,"")}}}.buttonStyle(TTButton(light:true,staff:true,compact:true))}.ttCard(staff:true)}}}
    var reviewsView:some View{VStack(alignment:.leading,spacing:12){Text("Customer feedback").font(.title.bold());Text("Today’s reviews").foregroundStyle(TT.staffMuted);ForEach(m.reviews){r in VStack(alignment:.leading,spacing:8){Text(nonempty(r.s("customer_name"),fallback:r.s("email"))).font(.headline);LabeledContent("Food",value:r.s("food_rating")+"/5");LabeledContent("Service",value:r.s("service_rating")+"/5");Text(r.s("comments"))}.ttCard(staff:true)};HStack{Button("Previous"){m.page=max(0,m.page-1);Task{await m.refresh()}}.disabled(m.page==0);Text("Page \(m.page+1)");Button("Next"){m.page+=1;Task{await m.refresh()}}.disabled(m.reviews.count<20)}.buttonStyle(TTButton(light:true,staff:true))}}
    var reportsView:some View{VStack(alignment:.leading,spacing:12){Text("Business reports").font(.title.bold());Picker("Report period",selection:$reportPeriod){Text("Today").tag("day");Text("This week").tag("week");Text("This month").tag("month");Text("This year").tag("year")}.pickerStyle(.segmented).onChange(of:reportPeriod){p in Task{await m.reportPeriod(p)}};if let r=m.report{LabeledContent("Sales",value:money(r.n("sales"))).ttCard(staff:true);LabeledContent("Orders",value:r.s("order_count")).ttCard(staff:true);LabeledContent("Served orders",value:r.s("sold_count")).ttCard(staff:true);LabeledContent("Cancelled",value:r.s("cancelled")).ttCard(staff:true);LabeledContent("Service requests",value:r.s("request_count")).ttCard(staff:true);LabeledContent("Completed requests",value:r.s("completed_requests")).ttCard(staff:true)}}}
    func syncSettings(){if let w=m.wifiSetting{wifiEnabled=w.b("enabled");wifiSSID=w.s("ssid");wifiPassword=w.s("password");wifiSecurity=nonempty(w.s("security"),fallback:"WPA");wifiHidden=w.b("hidden")};retentionDraft=m.retention;brandDraft=m.brandName}
    var settingsView:some View{
        VStack(alignment:.leading,spacing:14){
            Text("Restaurant settings").font(.title.bold())
            Picker("Settings",selection:$m.settingsPanel){ForEach(m.settingsPanels,id:\.self){Text($0).tag($0)}}.pickerStyle(.menu).onChange(of:m.settingsPanel){_ in Task{await m.refresh();syncSettings()}}
            switch m.settingsPanel {
            case "Tables":VStack(alignment:.leading,spacing:10){Text("Tables").font(.title2.bold());HStack{TextField("New table name",text:$tableName).textFieldStyle(.roundedBorder);Button("Add table"){Task{await m.addTable(tableName);tableName=""}}.buttonStyle(TTButton(staff:true,compact:true))};ForEach(m.tables){t in VStack(alignment:.leading,spacing:8){HStack{Text(t.s("table_name")).font(.headline);Spacer();StatusPill(value:t.s("availability_status"),staff:true)};Menu("Change status"){Button("Available"){Task{await m.tableStatus(t,"available")}};Button("Needs cleaning"){Task{await m.tableStatus(t,"needs_cleaning")}};Button("Cleaning"){Task{await m.tableStatus(t,"cleaning")}};Button("Unavailable"){tableReason="";unavailableTable=t}};HStack{Button("Reset session"){confirm=t};Button("Remove table",role:.destructive){deleteConfirm=t}.disabled(m.activeSessions.contains(where:{$0.s("table_id")==t.id}))}.buttonStyle(TTButton(light:true,staff:true,compact:true))}.ttCard(staff:true)}}
            case "Request retention":VStack(alignment:.leading,spacing:10){Text("Customer service settings").font(.title2.bold());Picker("Delete completed/cancelled requests after",selection:$retentionDraft){Text("1 day").tag("1");Text("7 days").tag("7");Text("30 days").tag("30");Text("90 days").tag("90");Text("1 year").tag("365");Text("Keep all history").tag("keep")};Button("Save setting"){Task{await m.saveRetention(retentionDraft)}}.buttonStyle(TTButton(staff:true));Text("Past records are loaded only on demand.").font(.caption).foregroundStyle(TT.staffMuted)}.ttCard(staff:true)
            case "Guest Wi-Fi":VStack(alignment:.leading,spacing:10){Text("Guest Wi-Fi").font(.title2.bold());Text("Share your guest network on the customer order-status page.").font(.caption);Toggle("Show guest Wi-Fi to customers",isOn:$wifiEnabled);TextField("Network name (SSID)",text:$wifiSSID).textFieldStyle(.roundedBorder);Picker("Security type",selection:$wifiSecurity){Text("WPA/WPA2/WPA3").tag("WPA");Text("Open").tag("nopass")};if wifiSecurity != "nopass"{SecureField("Guest Wi-Fi password",text:$wifiPassword).textFieldStyle(.roundedBorder)};Toggle("Hidden network",isOn:$wifiHidden);Button("Save Wi-Fi settings"){Task{await m.saveWifi(wifiEnabled,wifiSSID,wifiSecurity,wifiPassword,wifiHidden)}}.buttonStyle(TTButton(staff:true))}.ttCard(staff:true)
            case "Staff & access":VStack(alignment:.leading,spacing:10){Text("Staff & individual access").font(.title2.bold());if m.role=="owner"{Button("＋ Add new staff member"){staffAdd=true}.buttonStyle(TTButton(staff:true))};ForEach(m.staffMembers){r in HStack{VStack(alignment:.leading){Text(r.s("email")).font(.headline);Text(r.b("is_active") ? "Active":"Inactive").font(.caption).foregroundStyle(TT.staffMuted)};Spacer();StatusPill(value:r.s("role"),staff:true);if r.s("role") != "owner" && r.s("user_id") != m.currentUserID && (m.role=="owner" || (m.role=="manager" && r.s("role")=="manager")){Button("Edit"){editingStaff=r}.buttonStyle(TTButton(light:true,staff:true,compact:true))}}.ttCard(staff:true)}}
            case "Branding":VStack(alignment:.leading,spacing:10){Text("Restaurant branding").font(.title2.bold());TextField("Restaurant name",text:$brandDraft).textFieldStyle(.roundedBorder);HStack{BrandMark(logo:m.brandLogo,staff:true);Text(m.brandName).bold()};Button("Save branding"){Task{await m.saveBrand(brandDraft)}}.buttonStyle(TTButton(staff:true))}.ttCard(staff:true)
            default:Text("No available settings.")
            }
        }.onAppear{Task{await m.refresh();syncSettings()}}
    }
    var qrView:some View{VStack(alignment:.leading,spacing:14){Text("QR codes").font(.title.bold());ForEach([Row(raw:["id":"tableless","table_name":"Tableless orders"])]+m.tables.sorted{$0.s("table_name").localizedStandardCompare($1.s("table_name")) == .orderedAscending}){t in VStack(alignment:.center,spacing:8){Text(t.s("table_name")).font(.headline);QRPicture(code:m.qrLink(t)).frame(width:160,height:160);HStack{Button("Print"){printQR(m.qrLink(t))};ShareLink(item:m.qrLink(t))}.buttonStyle(TTButton(light:true,staff:true))}.ttCard(staff:true)}}}
    func printQR(_ code:String){guard let f=CIFilter(name:"CIQRCodeGenerator",parameters:["inputMessage":Data(code.utf8)]),let image=f.outputImage else{return};let ci=image.transformed(by:CGAffineTransform(scaleX:10,y:10));guard let cg=CIContext().createCGImage(ci,from:ci.extent) else{return};let c=UIPrintInteractionController.shared;c.printingItem=UIImage(cgImage:cg);c.present(animated:true)}
    var publicScreen:some View{VStack(alignment:.leading,spacing:16){Text("Public order screen").font(.title.bold());ForEach(["preparing","ready"],id:\.self){status in VStack(alignment:.leading){Text(title(status)).font(.title2.bold());ForEach(m.orders.filter{$0.s("status")==status}){o in Text("#"+o.s("order_number")).font(.system(size:38,weight:.heavy)).frame(maxWidth:.infinity).ttCard(staff:true)}}}}}

}
struct DishEditor:View {
    @ObservedObject var model:StaffModel
    let dish:Row?
    @Environment(\.dismiss) private var dismiss
    @State private var name=""
    @State private var category=""
    @State private var price=""
    @State private var description=""
    @State private var ingredients=""
    @State private var allergens=""
    @State private var image=""
    @State private var selectedPhoto:PhotosPickerItem?
    @State private var processing=false
    var body:some View{NavigationStack{Form{TextField("Item name",text:$name);Picker("Category",selection:$category){ForEach(model.categories.filter{$0.b("is_active")}){c in Text(c.s("name")).tag(c.id)}};TextField("Price (£)",text:$price).keyboardType(.decimalPad);TextField("Description",text:$description,axis:.vertical);TextField("Ingredients",text:$ingredients,axis:.vertical);TextField("Allergens (comma separated)",text:$allergens);PhotosPicker(selection:$selectedPhoto,matching:.images){Label("Upload image",systemImage:"photo")};if processing{ProgressView("Processing image…")};if let i=decodeImage(image){Image(uiImage:i).resizable().scaledToFit().frame(maxHeight:180);Button("Remove image",role:.destructive){image=""}};if !model.error.isEmpty{Text(model.error).foregroundStyle(.red)};Button("Save menu item"){Task{await model.saveDish(dish?.id ?? "",name,category,price,description,ingredients,allergens,image);if model.error.isEmpty{dismiss()}}}.disabled(processing || model.busy)}.navigationTitle("Menu editor").toolbar{Button("Close"){dismiss()}}.onAppear{name=dish?.s("name") ?? "";category=dish?.s("category_id") ?? model.categories.first?.id ?? "";price=dish?.s("price") ?? "";description=dish?.s("description") ?? "";ingredients=dish?.s("ingredients") ?? "";allergens=dish?.s("allergens") ?? "";image=dish?.s("image_url") ?? ""}.onChange(of:selectedPhoto){photo in Task{processing=true;defer{processing=false};if let data=try? await photo?.loadTransferable(type:Data.self),let original=UIImage(data:data){let ratio=min(1,1000/max(original.size.width,original.size.height));let size=CGSize(width:original.size.width*ratio,height:original.size.height*ratio);let scaled=UIGraphicsImageRenderer(size:size).image{_ in original.draw(in:CGRect(origin:.zero,size:size))};if let jpg=scaled.jpegData(compressionQuality:0.75){image="data:image/jpeg;base64,"+jpg.base64EncodedString()}}}}}}
}
struct StaffAccessEditor:View{
    @ObservedObject var model:StaffModel
    let row:Row
    @Environment(\.dismiss) private var dismiss
    @State private var role="manager"
    @State private var permissions:[String:Bool]=[:]
    var body:some View{NavigationStack{Form{Text(row.s("email"));Picker("Role",selection:$role){ForEach(["manager","kitchen","waiter"],id:\.self){Text(title($0)).tag($0)}}.disabled(model.role != "owner");if role=="manager"{ForEach(model.permissionsList.filter{model.role=="owner" || model.allowed($0)},id:\.self){p in Toggle(title(p),isOn:Binding(get:{permissions[p] ?? false},set:{permissions[p]=$0}))}};Button("Save access"){Task{await model.saveStaff(row,role,permissions);if model.error.isEmpty{dismiss()}}};if !model.error.isEmpty{Text(model.error).foregroundStyle(.red)}}.navigationTitle("Staff access").toolbar{Button("Close"){dismiss()}}.onAppear{role=row.s("role");permissions=row.object("permissions").raw.compactMapValues{$0 as? Bool}}}}
}
