import SwiftUI

private struct ResearcherLink: Decodable {
    struct Work: Decodable {
        let title,doi:String
    }
    let workspace_id,actor_id:UUID
    let revision:Int
    let researcher:String?
    let works:[Work]?
    let next_cursor:String?
}

struct ResearcherWorks: View {
    let api:NativeAPI
    let workspace:UUID
    @Binding var doi:String
    @State private var link:ResearcherLink?
    @State private var works:[ResearcherLink.Work]=[]
    @State private var nextCursor:String?
    @State private var browser:URL?
    @State private var loading=false
    @State private var notice=""
    var body:some View {
        DisclosureGroup("Public works from ORCID"){
            if let browser {
                Link("Manage the workspace link in your browser",destination:browser)
                Text("Sign in to the same account and choose this workspace. Return here to refresh.").font(.caption)
            }
            Button("Refresh researcher identity"){ Task { await load(nil) } }
            if let link,let researcher=link.researcher {
                Text(researcher)
                Button("Request first page of up to ten public DOIs"){ Task { await load(link) } }
                ForEach(works.indices,id:\.self){index in
                    let work=works[index]
                    Text(work.title)
                    Button("Select "+work.doi){ doi=work.doi }
                }
                if let cursor=nextCursor {
                    Button("Load next page"){ Task { await load(link,cursor:cursor) } }
                }
            }
            Text(notice).font(.caption)
        }.disabled(loading)
        .task { browser=try? await api.integrationLink() }
    }

    @MainActor private func load(_ previous:ResearcherLink?,cursor:String?=nil) async {
        guard !loading else { return }
        loading=true; notice=""
        if cursor==nil { works=[];nextCursor=nil }
        link=nil
        defer { loading=false }
        do {
            let actor=try await api.approvalIdentity()
            var command:[String:Any]=["operation":"status"]
            if let previous {
                guard previous.actor_id==actor else{throw APIError.denied}
                command=["operation":"works","revision":previous.revision]
                if let cursor { command["cursor"]=cursor }
            }
            let result=try await api.templateCommand(workspace,actor,"orcid",command)
            let value=try JSONDecoder().decode(ResearcherLink.self,from:result)
            guard value.actor_id==actor,value.workspace_id==workspace,value.revision>=0,
                  (value.works != nil)==(previous != nil),
                  (value.works ?? []).count<=10,
                  value.next_cursor.map({$0.utf8.count<=2048 && $0.range(of:"^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]{43}$",options:.regularExpression) != nil}) ?? true,
                  (previous != nil || value.next_cursor==nil),
                  (value.works ?? []).allSatisfy({$0.title.count<=240 && $0.doi.utf8.count<=173}),
                  try await api.approvalIdentity()==actor else{throw APIError.invalidResponse}
            if let previous {
                guard value.researcher==previous.researcher,value.revision==previous.revision else{throw APIError.denied}
                let page=value.works ?? []
                if cursor != nil {
                    let existing=Set(works.map(\.doi).map{$0.lowercased()})
                    works.append(contentsOf:page.filter{!existing.contains($0.doi.lowercased())})
                } else {
                    works=page
                }
            }
            nextCursor=value.next_cursor
            link=value
            if value.researcher==nil { notice="No linked researcher." }
            else if value.works?.isEmpty==true {
                notice=value.next_cursor == nil ? "No supported public DOI records returned." : "No supported DOI records on this page. Load the next page."
            }
        }catch is APIConflict {
            works=[];nextCursor=nil
            notice="Public works changed or continuation expired. Refresh researcher identity and request the first page again."
        }catch{
            nextCursor=nil
            notice="Could not continue public works. Refresh researcher identity and request the first page again."
        }
    }
}
