import UIKit
import SwiftUI
import VisionKit
import Security
import AVFoundation

typealias JSON = [String: Any]
struct Row: Identifiable {
    let raw: JSON
    var id: String { s("id").isEmpty ? s("menu_item_id") + ":" + s("guest_token") + ":" + s("purchaser_name") : s("id") }
    func s(_ key: String) -> String { if let v = raw[key] as? String { return v }; if let v = raw[key] as? NSNumber { return v.stringValue }; return "" }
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
    private let key = "sb_publishable_tXh1744T0g-X0JM8Dh5hIQ_8Vh5aocZ"
    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSON? = nil) async throws -> Any {
        guard var components = URLComponents(string: base + path) else { throw APIError("Invalid server address.") }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError("Invalid request.") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(key, forHTTPHeaderField: "apikey")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("return=representation", forHTTPHeaderField: "Prefer")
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
    private let api = API()
    private var refreshing = false
    private var loaded = false
    private var lastMenu = Date.distantPast
    private var lastWifi = Date.distantPast
    var locked: Bool { !saved.session.isEmpty || !saved.order.isEmpty }
    var tableActive: Bool { !saved.session.isEmpty && !ended }
    var basketCount: Int { tableActive ? cart.reduce(0){$0 + Int($1.n("quantity"))} : local.values.reduce(0,+) }
    var total: Double { tableActive ? cart.reduce(0){$0 + $1.n("quantity") * $1.n("unit_price")} : menu.reduce(0){$0 + $1.n("price") * Double(local[$1.id] ?? 0)} }
    func persist() { Vault.save(saved) }
    func act(_ work: () async throws -> Void) async {
        guard !busy, !refreshing else { return }; busy = true; error = ""; defer { busy = false }
        do { try await work() } catch { self.error = error.localizedDescription }
    }
    func boot() async { guard !loaded else { return }; loaded = true; await act { try await self.loadMenu(); try await self.refreshData() } }
    func loadMenu() async throws {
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
        guard !busy,!refreshing,!ended else { return }; refreshing=true; defer { refreshing=false }
        do { if Date().timeIntervalSince(lastMenu)>60 { try await loadMenu() }; try await refreshData() } catch { self.error=error.localizedDescription }
    }
    func refreshData() async throws {
        if tableActive {
            let state=rows(try await api.rpc("get_table_session_live_state",args())).first
            if let state, state.s("session_status") != "active" || !state.s("ended_at").isEmpty {
                ended=true; adding=false; return
            }
            if state == nil {
                if !rows(try await api.rpc("get_ended_table_session",args())).isEmpty { ended=true; adding=false; return }
                throw APIError("Could not verify this table session.")
            }
            if let state, !state.s("order_id").isEmpty, state.s("order_id") != saved.order { saved.order=state.s("order_id"); persist(); adding=false }
            if saved.order.isEmpty || adding { cart=rows(try await api.rpc("get_table_session_cart",args())) }
            let permission=rows(try await api.rpc("get_table_session_order_permission",args())).first
            canSubmit = !saved.host.isEmpty || permission?.raw["allow_guest_submit"] as? Bool == true
            if let g=rows(try await api.rpc("get_table_session_guests",args())).first { guests=g.rows("guests") }
            if !saved.host.isEmpty, let s=rows(try await api.rpc("get_table_session_sharing_status",["p_qr_token":saved.table])).first { sharing=s.raw["sharing_enabled"] as? Bool != false }
        }
        if !saved.order.isEmpty {
            let snapshot=try await api.rpc("get_tt_tracking_snapshot",credentials()) as? JSON ?? [:]
            if let r=snapshot["order"] as? JSON {
                var updated=r; if let payment=snapshot["payment"] as? String { updated["payment_status"]=payment }; order=Row(raw:updated)
            } else { throw APIError("Could not load your order.") }
            if tableActive {
                requests=rows(try await api.rpc("get_qr_service_requests",["p_qr_token":saved.table])).filter{$0.s("order_id")==saved.order || $0.s("order_id").isEmpty}
            }
            if Date().timeIntervalSince(lastWifi)>60 {
                wifi=rows(try await api.rpc("get_order_guest_wifi",credentials())).first; lastWifi=Date()
            }
        }
    }
    func change(_ id:String, delta:Int) async {
        await act {
            guard self.saved.order.isEmpty || self.adding, !self.ended else { throw APIError("This order is not editable.") }
            if self.tableActive {
                try await self.api.rpc("change_table_session_cart_item",["p_qr_token":self.saved.table,"p_session_id":self.saved.session,"p_menu_item_id":id,"p_delta":delta,"p_guest_label":self.saved.name,"p_guest_token":self.saved.guest])
                self.cart=rows(try await self.api.rpc("get_table_session_cart",self.args()))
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
                guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw APIError("Enter your name.") }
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
        guard result as? Bool == allow else { throw APIError("Permission change not confirmed.") }; self.notice="Ordering permission saved."
    } }
    func setSharing(_ enabled:Bool) async { await act {
        let result=try await self.api.rpc("set_table_session_sharing",["p_session_id":self.saved.session,"p_host_token":self.saved.host,"p_sharing_enabled":enabled])
        guard result as? Bool == enabled else { throw APIError("Sharing change not confirmed.") }; self.sharing=enabled
    } }
    func help(_ type:String) async { await act {
        guard self.tableActive else { throw APIError("Join a table first.") }
        var body:JSON=["p_qr_token":self.saved.table,"p_request_type":type,"p_message":NSNull()]
        if !self.saved.order.isEmpty { body["p_order_id"]=self.saved.order }
        try await self.api.rpc("submit_service_request",body);self.notice="Request sent. A team member has been notified.";try await self.refreshData()
    } }
    func home() { guard ended || (!tableActive && (["cancelled","completed"].contains(order?.s("status") ?? "") || (saved.orderType=="takeaway" && order?.s("status")=="served"))) else { return }; saved=Saved();persist();order=nil;wifi=nil;cart=[];guests=[];requests=[];ended=false;adding=false;local=[:];lastWifi=Date.distantPast }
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
struct StatusPill: View {
    let value:String
    var body:some View { Text(title(value)).font(.caption.weight(.semibold)).padding(.horizontal,10).padding(.vertical,6).background(accent.opacity(0.10),in:Capsule()).foregroundStyle(accent) }
}
struct CustomerRoot: View {
    @StateObject private var m=CustomerModel()
    @State private var scan=false
    @State private var link=""
    @State private var name=""
    @State private var code=""
    @State private var notes=""
    @State private var kind="dine_in"
    @State private var category=""
    @State private var basket=false
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    if m.busy { ProgressView().frame(maxWidth:.infinity) }
                    if !m.error.isEmpty { Label(m.error,systemImage:"exclamationmark.circle").font(.subheadline).foregroundStyle(.red) }
                    if !m.notice.isEmpty { Text(m.notice).font(.subheadline).foregroundStyle(.secondary) }
                    if m.ended { endedView }
                    else if !m.gate.isEmpty { joinView }
                    else if !m.saved.order.isEmpty && !m.adding { tracking }
                    else { menuView }
                }.padding()
            }.background(Color(uiColor:.systemGroupedBackground))
            .navigationTitle(m.saved.tableName.isEmpty ? "Table & Thyme" : m.saved.tableName)
            .toolbar { ToolbarItem(placement:.navigationBarTrailing) { if !m.ended && (m.saved.order.isEmpty || m.adding) && m.gate.isEmpty { Button {basket=true} label:{Label("\(m.basketCount)",systemImage:"basket")} } } }
            .safeAreaInset(edge:.bottom) { Text("Native build • 14 Dec 2026").font(.caption2).foregroundStyle(.secondary).padding(5).frame(maxWidth:.infinity).background(.regularMaterial) }
            .refreshable { await m.refresh() }
            .sheet(isPresented:$scan) { NavigationStack { NativeScanner { value in scan=false; Task{await m.inspect(value)} }.navigationTitle("Scan table QR").navigationBarTitleDisplayMode(.inline).toolbar{Button("Close"){scan=false}} }.ignoresSafeArea(edges:.bottom) }
            .sheet(isPresented:$basket){ NavigationStack { basketView.navigationTitle("Your basket").toolbar{Button("Close"){basket=false}} } }
            .task { await m.boot(); while !Task.isCancelled { try? await Task.sleep(nanoseconds:3_000_000_000); if phase == .active { await m.refresh() } } }
        }
    }
    var joinView:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(m.gate=="host" ? "Welcome to "+m.candidateName : "Join "+m.candidateName).font(.title2.bold())
            TextField("Your name",text:$name).textFieldStyle(.roundedBorder)
            if m.gate=="join" { TextField("6-digit code",text:$code).keyboardType(.numberPad).textFieldStyle(.roundedBorder) }
            Button(m.gate=="host" ? "Start table session" : "Join table"){Task{await m.join(name:name,code:code)}}.buttonStyle(.borderedProminent).disabled(m.busy)
            Button("Cancel"){m.gate="";m.candidate="";m.error=""}
        }
    }
    var menuView:some View {
        VStack(alignment:.leading,spacing:16) {
            if !m.locked {
                Text("Order something delicious").font(.largeTitle.bold()).foregroundStyle(accent)
                Button { Task { let allowed = await AVCaptureDevice.requestAccess(for: .video); if DataScannerViewController.isSupported && allowed && DataScannerViewController.isAvailable { scan=true } else { m.error="Camera unavailable. Paste your table link below." } } } label:{Label("Scan table QR",systemImage:"qrcode.viewfinder").frame(maxWidth:.infinity)}.buttonStyle(.borderedProminent)
                HStack {TextField("Paste table link",text:$link).textInputAutocapitalization(.never).textFieldStyle(.roundedBorder);Button("Join"){Task{await m.inspect(link)}}}
            }
            if m.tableActive {
                VStack(alignment:.leading,spacing:8) {
                    Text("At this table · \(m.guests.count) guests").font(.headline)
                    Text(m.guests.map{$0.s("name")}.joined(separator:", ")).foregroundStyle(.secondary)
                    if !m.saved.host.isEmpty {
                        Text("Join code: "+m.saved.invite).font(.title3.monospacedDigit().bold())
                        Toggle("Share table",isOn:Binding(get:{m.sharing},set:{v in Task{await m.setSharing(v)}}))
                        HStack{Button("Host only"){Task{await m.permission(false)}};Button("Anyone can order"){Task{await m.permission(true)}}}.buttonStyle(.bordered)
                    }
                    Button{Task{await m.help("assistance")}}label:{Label("Call waiter",systemImage:"bell")}
                }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:18))
            }
            if m.adding { Button("Back to order"){m.adding=false} }
            Text("Menu").font(.title.bold())
            ScrollView(.horizontal,showsIndicators:false){HStack{Button("All"){category=""}.buttonStyle(.bordered);ForEach(m.cats){c in Button(c.s("name")){category=c.id}.buttonStyle(.bordered)}}}
            ForEach(m.menu.filter{category.isEmpty || $0.s("category_id")==category}){dish in
                HStack(alignment:.top,spacing:12){
                    if let url=URL(string:dish.s("image_url")),url.scheme=="https" { AsyncImage(url:url){image in image.resizable().scaledToFill()} placeholder:{Color.secondary.opacity(0.1)}.frame(width:86,height:86).clipShape(RoundedRectangle(cornerRadius:12)) }
                    VStack(alignment:.leading,spacing:6){Text(dish.s("name")).font(.headline);Text(dish.s("description")).font(.subheadline).foregroundStyle(.secondary);if !dish.s("allergens").isEmpty{Text("Allergens: "+dish.s("allergens")).font(.caption)};Text(money(dish.n("price"))).font(.subheadline.bold())}
                    Spacer();Button{Task{await m.change(dish.id,delta:1)}}label:{Image(systemName:"plus.circle.fill").font(.title2)}.disabled(!dish.b("is_available") || m.busy)
                }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
            }
            if m.basketCount>0 { Button("View basket · "+money(m.total)){basket=true}.buttonStyle(.borderedProminent) }
        }
    }
    var basketView:some View {
        Form {
            if !m.error.isEmpty {Text(m.error).foregroundStyle(.red)}
            if m.tableActive {
                ForEach(Array(m.cart.enumerated()),id:\.offset){entry in let r=entry.element
                    HStack {VStack(alignment:.leading){Text(r.s("item_name"));Text(r.s("purchaser_name")).font(.caption)};Spacer();Text("×\(Int(r.n("quantity")))");if r.s("guest_token")==m.saved.guest{Button{Task{await m.change(r.s("menu_item_id"),delta:-1)}}label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless)}}
                }
            } else {
                ForEach(m.menu.filter{(m.local[$0.id] ?? 0)>0}){r in HStack{Text(r.s("name"));Spacer();Text("×\(m.local[r.id] ?? 0)");Button{Task{await m.change(r.id,delta:-1)}}label:{Image(systemName:"minus.circle")}.buttonStyle(.borderless)}}
                TextField("Your name",text:$name);Picker("Order type",selection:$kind){Text("Dine in").tag("dine_in");Text("Takeaway").tag("takeaway")}
            }
            TextField("Order notes",text:$notes)
            LabeledContent("Total",value:money(m.total))
            Button(m.adding ? "Submit addition" : "Place order"){Task{await m.checkout(name:name,notes:notes,type:kind);if !m.saved.order.isEmpty && !m.adding{basket=false}}}.disabled(m.busy || m.basketCount==0 || (m.tableActive && !m.canSubmit))
            if m.tableActive && !m.canSubmit {Text("Only the table host can submit.")}
        }
    }
    var tracking:some View {
        VStack(alignment:.leading,spacing:14){
            if let o=m.order {
                Text("Order #"+o.s("order_number")).font(.largeTitle.bold());StatusPill(value:o.s("status"))
                let lines=o.rows("order_items").isEmpty ? o.rows("items"):o.rows("order_items")
                ForEach(Array(lines.enumerated()),id:\.offset){entry in let r=entry.element
                    HStack {VStack(alignment:.leading){Text("\(Int(r.n("quantity"))) × "+nonempty(r.s("item_name"),fallback:r.s("name")));Text(r.s("purchaser_name")).font(.caption)};Spacer();StatusPill(value:nonempty(r.s("kitchen_status"),fallback:r.s("item_status")))}
                }
                LabeledContent("Total",value:money(o.n("subtotal")));LabeledContent("Payment",value:title(nonempty(o.s("payment_status"),fallback:"unknown")))
                if m.tableActive && !["completed","cancelled"].contains(o.s("status")) {
                    Button("Add to order"){m.adding=true;Task{await m.refresh()}}.buttonStyle(.borderedProminent)
                    HStack{Button{Task{await m.help("assistance")}}label:{Label("Help",systemImage:"bell")};Button{Task{await m.help("bill")}}label:{Label("Bill",systemImage:"receipt")};Button{Task{await m.help("cutlery")}}label:{Label("Cutlery",systemImage:"fork.knife")}}.buttonStyle(.bordered)
                    ForEach(m.requests){r in HStack{Text(title(r.s("request_type")));Spacer();StatusPill(value:r.s("status"))}}
                }
                if let wifi=m.wifi { VStack(alignment:.leading,spacing:8){Text("Guest Wi-Fi").font(.headline);LabeledContent("Network",value:wifi.s("ssid"));Button("Copy network name"){UIPasteboard.general.string=wifi.s("ssid")};if wifi.s("security") != "nopass" {LabeledContent("Password",value:wifi.s("password"));Button("Copy password"){UIPasteboard.general.string=wifi.s("password")}}}.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:12)) }
                ShareLink(item:receipt(o)) {Label("Share receipt",systemImage:"square.and.arrow.up")}
                if !m.tableActive && (["completed","cancelled"].contains(o.s("status")) || (m.saved.orderType=="takeaway" && o.s("status")=="served")) {Button("Back to home"){m.home()}.buttonStyle(.borderedProminent)}
            } else {ProgressView("Loading your order…")}
        }
    }
    func receipt(_ order:Row)->String {
        let lines=order.rows("order_items").isEmpty ? order.rows("items"):order.rows("order_items")
        return (["Table & Thyme","Order #"+order.s("order_number"),"Payment: "+order.s("payment_status")]+lines.filter{!["pending","rejected","cancelled"].contains($0.s("item_status"))}.map{"\(Int($0.n("quantity"))) × "+$0.s("item_name")+" "+money($0.n("line_total"))}+["Total: "+money(order.n("subtotal"))]).joined(separator:"\n")
    }
    var endedView:some View { VStack(alignment:.leading,spacing:14){Image(systemName:"checkmark.circle.fill").font(.system(size:56)).foregroundStyle(.green);Text("Thank you for dining with us").font(.largeTitle.bold());Text("Your table session has ended.");Button("Back to home"){m.home()}.buttonStyle(.borderedProminent)} }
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
    private var refreshing=false
    private var userID=""
    var role:String {member?.s("role") ?? ""}
    func allowed(_ key:String)->Bool {
        guard let member,member.b("is_active") else{return false}
        if role=="owner" {return true}
        if role=="manager" {return key=="staff" || member.object("permissions").b(key)}
        return (role=="kitchen" && key=="kitchen") || (role=="waiter" && key=="waiter")
    }
    var workspaces:[String] {
        var all:[String]=[]
        if ["owner","manager"].contains(role) {
            if allowed("dashboard") || allowed("orders") {all.append("Management")}
            if allowed("orders") {all.append("History")}
            if allowed("staff"){all.append("Settings")}
        }
        if allowed("kitchen"){all.append("Kitchen")}
        if allowed("waiter"){all.append("Waiter")}
        return all
    }
    func act(_ work:() async throws -> Void) async {
        guard !busy,!refreshing else{return};busy=true;error="";defer{busy=false}
        do{try await work()}catch{self.error=error.localizedDescription}
    }
    func login(email:String,password:String) async {
        await act {
            let r=try await self.api.request("/auth/v1/token",method:"POST",query:[.init(name:"grant_type",value:"password")],body:["email":email,"password":password]) as? JSON ?? [:]
            let auth=Row(raw:r);let token=auth.s("access_token");let user=auth.object("user").s("id")
            guard !token.isEmpty,!user.isEmpty else{throw APIError("Sign in failed.")}
            self.api.token=token; self.userID=user
            do{try await self.verifyMember();self.workspace=self.role=="kitchen" ? "Kitchen":self.role=="waiter" ? "Waiter":self.workspaces.first ?? "";guard !self.workspace.isEmpty else{throw APIError("No permitted workspace.")};try await self.load()}catch{self.logout();throw error}
        }
    }
    func verifyMember() async throws {
        let m=try await api.select("restaurant_members","role,permissions,is_active",[("restaurant_id","eq."+rid),("user_id","eq."+userID)])
        guard let row=m.first,row.b("is_active"),["owner","manager","kitchen","waiter"].contains(row.s("role")) else {logout();throw APIError("This account has no active restaurant access.")}
        member=row
        if !workspace.isEmpty && !workspaces.contains(workspace){workspace=workspaces.first ?? "";orders=[];tables=[];requests=[];waiterOrders=[]}
    }
    func logout(){api.token=nil;member=nil;workspace="";orders=[];tables=[];requests=[];waiterOrders=[];history=[];userID=""}
    func refresh() async {
        guard member != nil,!busy,!refreshing else{return};refreshing=true;defer{refreshing=false}
        do{try await verifyMember();try await load()}catch{self.error=error.localizedDescription}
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
        case "Management":
            if allowed("dashboard") || allowed("orders") {
                tables=try await api.select("dining_tables","id,table_name,availability_status,is_active",[("restaurant_id","eq."+rid),("is_active","eq.true"),("order","table_name.asc")])
                orders=try await api.select("orders",fields,[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","150")]+bounds(Date()))
            }
            if allowed("requests") {requests=try await api.select("service_requests","id,request_type,message,status,table_id,order_id,table_name_snapshot,dining_tables(table_name),created_at",[("restaurant_id","eq."+rid),("status","in.(open,acknowledged,accepted)"),("order","created_at.asc")]+bounds(Date()))}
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
        try await self.api.rpc("resolve_waiter_request",["p_request_id":r.id,"p_status":status]);try await self.load()
    }}
    func reset(_ t:Row) async {await act{
        guard self.allowed("tables") || self.allowed("dashboard") else{throw APIError("Not permitted.")}
        try await self.api.rpc("reset_table_for_next_customer",["p_table_id":t.id]);try await self.load()
    }}
    func historyLoad() async {await act{
        guard self.allowed("orders") else{throw APIError("Not permitted.")}
        self.history=try await self.api.select("orders",self.fields,[("restaurant_id","eq."+rid),("order","created_at.desc"),("limit","100")]+self.bounds(self.historyDate))
    }}
}
struct StaffRoot:View {
    @StateObject private var m=StaffModel()
    @State private var email=""
    @State private var password=""
    @State private var lane="queued"
    @State private var confirm:Row?
    @State private var selectedTable=""
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack {
            Group {
                if m.member==nil { Form{
                    Section("Staff sign in"){TextField("Email",text:$email).textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never);SecureField("Password",text:$password).textContentType(.password);Button("Sign in"){Task{await m.login(email:email,password:password);password=""}}.disabled(m.busy)}
                    if m.busy{ProgressView()};if !m.error.isEmpty{Text(m.error).foregroundStyle(.red)}
                } }
                else {ScrollView{VStack(alignment:.leading,spacing:16){
                    if m.workspaces.count>1 {Picker("Workspace",selection:$m.workspace){ForEach(m.workspaces,id:\.self){Text($0).tag($0)}}.pickerStyle(.menu).onChange(of:m.workspace){_ in Task{await m.refresh()}}}
                    if !m.error.isEmpty{Text(m.error).foregroundStyle(.red)}
                    if m.busy{ProgressView()}
                    switch m.workspace {
                    case "Management": management
                    case "Kitchen": kitchen
                    case "Waiter": waiter
                    case "History": history
                    case "Settings": Text("Signed in as "+title(m.role)).font(.headline);Text("Staff access and restaurant settings are not yet available in this native build.").foregroundStyle(.secondary)
                    default:Text("No permitted workspace.")
                    }
                }.padding()}.background(Color(uiColor:.systemGroupedBackground)).refreshable{await m.refresh()} }
            }
            .navigationTitle(m.member==nil ? "Restaurant Staff" : m.workspace)
            .toolbar{if m.member != nil{ToolbarItem(placement:.navigationBarTrailing){Button("Sign out"){m.logout()}}}}
            .safeAreaInset(edge:.bottom){Text("Native build • 14 Dec 2026").font(.caption2).foregroundStyle(.secondary).padding(5).frame(maxWidth:.infinity).background(.regularMaterial)}
            .task{while !Task.isCancelled{try? await Task.sleep(nanoseconds:5_000_000_000);if phase == .active{await m.refresh()}}}
            .confirmationDialog("End this table session?",isPresented:Binding(get:{confirm != nil},set:{if !$0{confirm=nil}}),titleVisibility:.visible){Button("End session",role:.destructive){if let r=confirm{Task{await m.reset(r)}};confirm=nil};Button("Cancel",role:.cancel){confirm=nil}}
        }
    }
    var management:some View {
        VStack(alignment:.leading,spacing:14){
            Text("Today's tables").font(.title2.bold())
            LazyVGrid(columns:[GridItem(.adaptive(minimum:140))],spacing:10){
                ForEach(m.tables){t in
                    let os=m.orders.filter{$0.s("table_id")==t.id && !m.locked($0)}
                    let alerts=m.requests.filter{$0.s("table_id")==t.id}
                    Button{selectedTable=selectedTable==t.id ? "":t.id}label:{
                        VStack(alignment:.leading,spacing:7){
                            Text(t.s("table_name")).font(.headline)
                            StatusPill(value:os.isEmpty ? nonempty(t.s("availability_status"),fallback:"idle"):"busy")
                            if !os.isEmpty{Text("\(os.count) active order(s)").font(.caption)}
                            if !alerts.isEmpty{Label("\(alerts.count) requests",systemImage:"bell.fill").font(.caption).foregroundStyle(.orange)}
                        }.frame(maxWidth:.infinity,alignment:.leading).padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(os.contains{$0.s("status")=="pending"} || !alerts.isEmpty ? Color.orange:Color.clear,lineWidth:2))
                    }.buttonStyle(.plain)
                }
            }
            if let t=m.tables.first(where:{$0.id==selectedTable}),m.allowed("tables") || m.allowed("dashboard"){Button("Ready for next customer"){confirm=t}.buttonStyle(.bordered)}
            Text("Today's orders").font(.title2.bold())
            ForEach(m.orders.filter{selectedTable.isEmpty || $0.s("table_id")==selectedTable}){o in orderCard(o,manage:m.allowed("orders"))}
            if m.allowed("requests"){Text("Requests").font(.title2.bold());ForEach(m.requests){requestCard($0)}}
        }
    }
    func orderCard(_ o:Row,manage:Bool)->some View {
        VStack(alignment:.leading,spacing:10){
            HStack{Text("#"+o.s("order_number")+" · "+m.tableName(o)).font(.headline);Spacer();StatusPill(value:o.s("status"))}
            if !o.s("customer_notes").isEmpty{Text(o.s("customer_notes")).font(.caption)}
            ForEach(o.rows("order_items")){i in
                VStack(alignment:.leading,spacing:5){HStack{Text("\(Int(i.n("quantity"))) × "+i.s("item_name"));Spacer();StatusPill(value:i.s("item_status"))}
                    if manage && !m.locked(o) && i.s("item_status")=="pending" {HStack{Button("Accept"){Task{await m.item(o,i,"accepted")}};Button("Reject",role:.destructive){Task{await m.item(o,i,"rejected")}}}.buttonStyle(.bordered)}
                }
            }
            LabeledContent("Total",value:money(o.n("subtotal")))
            if manage && !m.locked(o) {
                if o.s("status")=="pending"{HStack{Button("Accept order"){Task{await m.updateOrder(o,"status","accepted")}};Button("Reject order",role:.destructive){Task{await m.updateOrder(o,"status","cancelled")}}}.buttonStyle(.bordered)}
                Menu("Payment: "+title(o.s("payment_status"))){Button("Paid"){Task{await m.updateOrder(o,"payment_status","paid")}};Button("Unpaid"){Task{await m.updateOrder(o,"payment_status","unpaid")}}}
            }else if m.locked(o){Label("Locked",systemImage:"lock").font(.caption)}
        }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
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
                    Button(lane=="queued" ? "Start preparing":lane=="preparing" ? "Mark ready":"Mark served"){Task{await m.advance(o,lane,items)}}.buttonStyle(.borderedProminent).disabled(m.busy || (lane=="ready" && o.s("table_id").isEmpty && o.s("order_type") != "takeaway"))
                }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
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
                if o.s("claim")=="mine"{HStack{Button("Mark served"){Task{await m.advance(o,"ready",o.rows("items"))}};Button("Release"){Task{await m.claim(o,release:true)}}}.buttonStyle(.bordered)}
                else if o.s("claim")=="other"{Text("Taken by another waiter").foregroundStyle(.secondary)}
                else{Button("Take order"){Task{await m.claim(o,release:false)}}.buttonStyle(.borderedProminent)}
            }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))}
            Text("Incoming requests").font(.title2.bold());if m.requests.isEmpty{Text("No incoming requests.").foregroundStyle(.secondary)};ForEach(m.requests){requestCard($0)}
        }
    }
    func requestCard(_ r:Row)->some View {
        VStack(alignment:.leading,spacing:8){
            HStack{Text(title(r.s("request_type"))).font(.headline);Spacer();StatusPill(value:r.s("status"))}
            Text(nonempty(r.s("table_name"),fallback:r.object("dining_tables").s("table_name")));Text(r.s("message"))
            HStack{if r.s("status")=="open"{Button("Help is on the way"){Task{await m.resolve(r,"acknowledged")}}};Button("Resolve"){Task{await m.resolve(r,"completed")}}}.buttonStyle(.bordered)
        }.padding().background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:16))
    }
    var history:some View {VStack(alignment:.leading,spacing:12){DatePicker("Date",selection:$m.historyDate,displayedComponents:.date);Button("Load past orders"){Task{await m.historyLoad()}}.buttonStyle(.borderedProminent);ForEach(m.history){orderCard($0,manage:false)}}}
}
