import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

private struct BillingInvoice:Decodable,Identifiable {
    struct Terms:Decodable {let month,currency,kind:String;let amount_due_minor:Int}
    struct Totals:Decodable {let total_minor,amount_due_minor:String}
    let id,workspace_id:UUID
    let state,review_digest,rounding:String
    let currency_precision:Int
    let history_complete:Bool
    let snapshot:Terms
    let totals:Totals
}
private struct BillingLedger:Decodable {
    struct Offer:Decodable {let label:String;let change:[String:String]}
    struct Receipt:Decodable {
        let id,actor:UUID
        let revision:Int
        let action,request_digest:String
        let invoice_id:UUID?
        let reviewed_digest:String?
        let reused:Bool
    }
    let workspace_id,actor_id:UUID
    let revision,members,invoice_count,invoice_limit,history_count,history_limit,adjustment_limit:Int
    let entitled,reporting,payments_enabled,can_edit,history_complete:Bool
    let max_adjustment_minor,rounding:String
    let currency_precision:[String:Int]
    let actions:[Offer]
    let invoices:[BillingInvoice]
    let selected_invoice:BillingInvoice?
    let next_invoice_id:UUID?
    let next_history_revision:Int?
    let command_receipt:Receipt?
}
private struct BillingFile:FileDocument {
    static var readableContentTypes:[UTType]{[.json]}
    var bytes:Data
    init(_ bytes:Data){self.bytes=bytes}
    init(configuration:ReadConfiguration)throws{
        guard let data=configuration.file.regularFileContents,data.count<=131072 else{throw APIError.invalidResponse}
        bytes=data
    }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper{FileWrapper(regularFileWithContents:bytes)}
}
private struct BillingPending {
    let actor:UUID
    let id:UUID
    let revision:Int
    let action,label,display:String
    let invoice:UUID?
    let digest:String?
    let command:[String:Any]
}

struct BillingView:View {
    let api:NativeAPI
    let workspace:UUID
    @State private var ledger:BillingLedger?
    @State private var report=""
    @State private var selectedReport=""
    @State private var choice:BillingLedger.Offer?
    @State private var taxLabel=""
    @State private var tax=""
    @State private var rate=""
    @State private var jurisdiction=""
    @State private var reference=""
    @State private var note=""
    @State private var amount=""
    @State private var reason=""
    @State private var treatment="taxable"
    @State private var lookup=""
    @State private var pending:BillingPending?
    @State private var confirmed=false
    @State private var busy=false
    @State private var notice=""
    @State private var epoch=UUID()
    @State private var activeRequest:Task<Void,Never>?
    @State private var prepared:(Data,String)?
    @State private var exporting=false
    @State private var output=BillingFile(Data())
    @State private var filename="thinkframe-internal-invoice.json"

    var body:some View {
        Form {
            WorkspaceEntitlements(api:api,workspace:workspace).id(workspace)
            Text("Internal allocation records. No payment is due. Prices, rates and tax information are supplied by the workspace owner.")
            Button("Refresh latest invoices"){send()}
            TextField("Retained invoice ID",text:$lookup)
            Button("Read retained invoice"){
                guard let id=UUID(uuidString:lookup) else{notice="Enter a complete invoice ID.";return}
                send(["invoice_id":id.uuidString.lowercased()])
            }
            Text(notice)
            if let current=ledger {
                Text("Shared revision \(current.revision) · \(current.members) active members · \(current.invoice_count) retained invoices")
                Text(current.entitled ? "Internal invoicing enabled":"Internal invoicing inactive")
                ForEach(current.invoices){invoice in
                    Section(invoice.snapshot.month+" · "+invoice.state){
                        Text(invoice.totals.total_minor+" "+invoice.snapshot.currency+" minor units · Two decimal places; integer half-up rounding.")
                        Text(invoice.id.uuidString.lowercased()).textSelection(.enabled)
                        Button("Review invoice and adjustment history"){send(["invoice_id":invoice.id.uuidString.lowercased()])}
                    }
                }
                if let cursor=current.next_invoice_id {
                    Button("Read older invoice page"){send(["before_invoice_id":cursor.uuidString.lowercased()])}
                }
                if let invoice=current.selected_invoice {
                    Section("Selected invoice"){
                        Text(invoice.snapshot.month+" · "+invoice.state+" · "+invoice.totals.total_minor+" "+invoice.snapshot.currency+" minor units")
                        DisclosureGroup("Immutable terms, effective totals and audit history"){
                            Text(verbatim:selectedReport).textSelection(.enabled)
                        }
                        if !invoice.history_complete {
                            Text("This legacy invoice predates exact lifecycle review receipts. Missing evidence is not reconstructed.")
                        }
                        Button("Prepare private JSON export"){send(["invoice_id":invoice.id.uuidString.lowercased(),"export":"json"])}
                    }
                }
                if let (data,name)=prepared {
                    Button("Save verified "+name){output=BillingFile(data);filename=name;exporting=true}
                }
                DisclosureGroup("Owner terms and shared billing history page"){
                    Text(verbatim:report).textSelection(.enabled)
                }
                Text(current.history_complete ? "All shared ledger events are displayed.":
                    "Showing a page of up to \(current.history_limit) of \(current.history_count) shared ledger events. Select an invoice for its own retained history.")
                if let cursor=current.next_history_revision {
                    Button("Read older administrative events"){send(["before_history_revision":cursor])}
                }
                if current.can_edit {
                    Menu("Choose an internal decision"){
                        ForEach(Array(current.actions.enumerated()),id:\.offset){_,offer in
                            Button(offer.label){choose(offer)}
                        }
                    }
                    if let selected=choice {
                        Text(selected.label)
                        if selected.change["action"]=="subscribe" {
                            TextField("Owner tax label",text:$taxLabel)
                            TextField("Tax basis points",text:$tax)
                            TextField("Minor units per million verified tokens",text:$rate)
                            TextField("Owner-supplied jurisdiction (optional)",text:$jurisdiction)
                            TextField("Owner-supplied tax reference (optional)",text:$reference)
                            TextField("Owner tax note (optional)",text:$note)
                        }
                        if selected.change["action"]=="adjust" {
                            TextField("Signed adjustment in integer minor units",text:$amount)
                            Picker("Owner-selected tax treatment",selection:$treatment){
                                Text("Taxable").tag("taxable");Text("Non-taxable").tag("non_taxable")
                            }
                        }
                        if ["adjust","reverse_adjustment"].contains(selected.change["action"] ?? "") {
                            TextField("Reason retained in immutable history",text:$reason)
                        }
                        Button("Prepare exact owner review"){prepare(selected,current)}
                    }
                    if let review=pending {
                        Section("Exact decision review"){
                            Text(review.label)
                            Text("Actor "+review.actor.uuidString.lowercased()+" · Workspace "+workspace.uuidString.lowercased()+" · Shared revision \(review.revision)")
                            if let digest=review.digest {Text("Reviewed invoice digest "+digest).textSelection(.enabled)}
                            Text(verbatim:review.display).textSelection(.enabled)
                            Toggle("Confirm this exact internal decision",isOn:$confirmed)
                            Button("Record reviewed decision"){send(["change":review.command],review:review)}.disabled(!confirmed)
                        }
                    }
                }else{Text("Read only. Owner authorization and both write gates are required for changes.")}
            }
        }.disabled(busy).navigationTitle("Internal billing")
            .onChange(of:inputs){_,_ in pending=nil;confirmed=false}
            .onChange(of:workspace){_,_ in invalidate()}
            .onDisappear{invalidate()}
            .fileExporter(isPresented:$exporting,document:output,contentType:.json,defaultFilename:filename){result in
                switch result {case .success:notice="Verified private invoice exported.";case .failure:notice="Private export was cancelled or unavailable."}
                output=BillingFile(Data())
            }
    }

    private var inputs:[String]{[taxLabel,tax,rate,jurisdiction,reference,note,amount,reason,treatment]}
    private func choose(_ offer:BillingLedger.Offer){
        choice=offer;pending=nil;confirmed=false;taxLabel="";tax="";rate="";jurisdiction="";reference="";note="";amount="";reason="";treatment="taxable"
    }
    private func invalidate(){
        epoch=UUID();activeRequest?.cancel();activeRequest=nil;ledger=nil;report="";selectedReport=""
        choice=nil;pending=nil;prepared=nil;confirmed=false;busy=false;output=BillingFile(Data());exporting=false
    }
    private func prepare(_ offer:BillingLedger.Offer,_ current:BillingLedger){
        do{
            let id=UUID();var command:[String:Any]=offer.change
            command["id"]=id.uuidString.lowercased();command["revision"]=current.revision;command["consent"]=true
            if offer.change["action"]=="subscribe" {
                guard let bps=Int(tax),String(bps)==tax,let unit=Int(rate),String(unit)==rate else{throw APIError.invalidResponse}
                command["tax_label"]=taxLabel.trimmingCharacters(in:.whitespacesAndNewlines);command["tax_bps"]=bps;command["rate_minor"]=unit
                var info:[String:String]=[:]
                for (key,value) in [("jurisdiction",jurisdiction),("reference",reference),("note",note)] {
                    let text=value.trimmingCharacters(in:.whitespacesAndNewlines);if !text.isEmpty{info[key]=text}
                }
                if !info.isEmpty{command["tax_information"]=info}
            }
            if offer.change["action"]=="adjust" {
                command["amount_minor"]=amount.trimmingCharacters(in:.whitespacesAndNewlines);command["tax_treatment"]=treatment
            }
            if ["adjust","reverse_adjustment"].contains(offer.change["action"] ?? "") {
                command["reason"]=reason.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            let display=String(decoding:try JSONSerialization.data(withJSONObject:command,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
            pending=BillingPending(actor:current.actor_id,id:id,revision:current.revision,action:offer.change["action"] ?? "",label:offer.label,
                display:display,invoice:offer.change["invoice_id"].flatMap(UUID.init(uuidString:)),digest:offer.change["expected_digest"],command:command)
            confirmed=false;notice="Review the exact command and current invoice before confirming."
        }catch{pending=nil;confirmed=false;notice="Enter exact integer terms before preparing review."}
    }
    private func valid(_ invoice:BillingInvoice)->Bool{
        invoice.workspace_id==workspace && ["draft","issued","void"].contains(invoice.state) &&
        invoice.review_digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil &&
        invoice.currency_precision==2 && invoice.rounding=="half_up_minor_unit" && invoice.snapshot.kind=="internal_invoice" &&
        invoice.snapshot.amount_due_minor==0 && invoice.totals.amount_due_minor=="0" && ["USD","EUR","GBP","INR"].contains(invoice.snapshot.currency)
    }
    private func send(_ body:[String:Any]=[:],review:BillingPending?=nil){
        guard !busy,review==nil || confirmed else{return}
        let requestEpoch=epoch
        busy=true;prepared=nil;pending=nil;confirmed=false;choice=nil
        activeRequest=Task { @MainActor in
            defer{if requestEpoch==epoch{busy=false;activeRequest=nil}}
            do{
                let actor=try await api.approvalIdentity()
                guard requestEpoch==epoch,review==nil || review?.actor==actor else{throw APIError.denied}
                let data=try await api.templateCommand(workspace,actor,"billing",body)
                try Task.checkCancellation()
                guard requestEpoch==epoch,try await api.approvalIdentity()==actor else{throw APIError.denied}
                let result=try JSONDecoder().decode(BillingLedger.self,from:data)
                guard result.workspace_id==workspace,result.actor_id==actor,!result.payments_enabled,result.revision>=0,
                    result.invoice_limit==10,result.invoices.count<=10,result.history_limit==50,result.adjustment_limit==32,
                    result.max_adjustment_minor=="10000000000000",result.rounding=="half_up_minor_unit",
                    result.currency_precision==["USD":2,"EUR":2,"GBP":2,"INR":2],result.actions.count<=1024,
                    result.invoices.allSatisfy(valid),result.selected_invoice.map(valid) ?? true,
                    result.next_invoice_id==nil || result.invoices.count==10 && result.invoices.last?.id==result.next_invoice_id,
                    let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw APIError.invalidResponse}
                guard let events=raw["history"] as? [[String:Any]],events.count<=50,
                    result.next_history_revision==nil || events.count==50 && events.last?["revision"] as? Int==result.next_history_revision
                    else{throw APIError.invalidResponse}
                if let before=body["before_history_revision"] as? Int {
                    guard events.allSatisfy({($0["revision"] as? Int).map{$0<before} ?? false}) else{throw APIError.invalidResponse}
                }
                if let review {
                    guard let receipt=result.command_receipt,receipt.id==review.id,receipt.actor==actor,receipt.action==review.action,
                        receipt.revision>review.revision,receipt.revision<=result.revision,
                        receipt.invoice_id==(review.action=="draft" ? review.id:review.invoice),receipt.reviewed_digest==review.digest,
                        receipt.request_digest.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else{throw APIError.invalidResponse}
                }else{guard result.command_receipt==nil else{throw APIError.invalidResponse}}
                if let wanted=body["invoice_id"] as? String {
                    guard result.selected_invoice?.id==UUID(uuidString:wanted) else{throw APIError.invalidResponse}
                }
                var snapshot=raw;snapshot.removeValue(forKey:"actions");snapshot.removeValue(forKey:"export")
                report=String(decoding:try JSONSerialization.data(withJSONObject:snapshot,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
                selectedReport=""
                if let selected=raw["selected_invoice"] as? [String:Any]{
                    selectedReport=String(decoding:try JSONSerialization.data(withJSONObject:selected,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
                }
                if body["export"] as? String=="json" {
                    guard let selected=result.selected_invoice,let artifact=raw["export"] as? [String:Any],
                        artifact["workspace_id"] as? String==workspace.uuidString.lowercased(),
                        artifact["invoice_id"] as? String==selected.id.uuidString.lowercased(),artifact["review_digest"] as? String==selected.review_digest,
                        artifact["mime"] as? String=="application/json",let name=artifact["filename"] as? String,
                        name=="thinkframe-internal-invoice-"+selected.id.uuidString.lowercased()+".json",
                        let encoded=artifact["data"] as? String,encoded.utf8.count<=174764,let bytes=Data(base64Encoded:encoded),
                        bytes.base64EncodedString()==encoded,(1...131072).contains(bytes.count),artifact["bytes"] as? Int==bytes.count,
                        SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()==artifact["sha256"] as? String,
                        let document=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                        document["schema"] as? String=="thinkframe.internal-invoice-export.v1",document["payments_enabled"] as? Bool==false,
                        document["amount_due_minor"] as? String=="0",let retained=document["invoice"] as? [String:Any],
                        retained["id"] as? String==selected.id.uuidString.lowercased(),retained["workspace_id"] as? String==workspace.uuidString.lowercased(),
                        retained["review_digest"] as? String==selected.review_digest else{throw APIError.invalidResponse}
                    prepared=(bytes,name)
                }else{guard raw["export"] is NSNull else{throw APIError.invalidResponse}}
                ledger=result;notice=review != nil ? "Exact internal decision confirmed. Current invoice state and history refreshed.":
                    (prepared==nil ? "Current internal records loaded.":"Private invoice export integrity verified.")
            }catch is CancellationError{}catch{
                if requestEpoch==epoch{ledger=nil;report="";selectedReport="";prepared=nil;notice="Record or decision unconfirmed. Read current history before preparing another change. No retry was sent."}
            }
        }
    }
}
