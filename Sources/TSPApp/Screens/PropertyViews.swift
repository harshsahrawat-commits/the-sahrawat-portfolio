import SwiftUI
import TSPCore
import UniformTypeIdentifiers

struct PropertiesView: View {
    @EnvironmentObject var app: AppState
    @State private var properties: [Property] = []
    @State private var editing: EditTarget?

    var body: some View {
        let shown = properties.filter { $0.share(for: app.person) > 0 }
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Properties") { AddButton { editing = EditTarget(recordId: nil, values: ["kind": "flat", "area_unit": "sqft"]) } }
            HStack(spacing: 20) {
                Stat(label: "Worth now", value: Money.full(shown.map { ($0.value ?? $0.cost ?? 0) * $0.share(for: app.person) }.reduce(0, +)), big: true, onDark: true).tile(.navy)
                    .foregroundStyle(Color.paper)
                Stat(label: "Rent a month", value: Money.full(shown.compactMap { p in p.rentMonthly.map { $0 * p.share(for: app.person) } }.reduce(0, +)), big: true).tile(.lime)
                Stat(label: "Property tax a year", value: Money.full(shown.compactMap { p in p.propertyTaxYearly.map { $0 * p.share(for: app.person) } }.reduce(0, +)), big: true).tile()
            }
            if shown.isEmpty {
                EmptyState(icon: "prop", title: "No properties yet",
                           detail: "Add each one: what it is, who owns it, what it's worth, rent, tax and papers.",
                           actionTitle: "Add a property") { editing = EditTarget(recordId: nil, values: ["kind": "flat", "area_unit": "sqft"]) }
                    .tile()
            }
            if !shown.isEmpty { pictureAndWords(shown) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                ForEach(shown) { p in card(p) }
            }
            if !shown.isEmpty {
                EachPersonTile(empty: "No property") { pid in
                    let worth = properties.map { ($0.value ?? $0.cost ?? 0) * $0.share(for: pid) }.reduce(0, +)
                    return worth > 0 ? Money.full(worth) : nil
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.property, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { properties = (try? await app.store.properties()) ?? [] }
    }

    /// What each is worth, and what it means (the PPF page's layout). Worth is each person's share on their own view.
    func pictureAndWords(_ shown: [Property]) -> some View {
        // On one person's view, worth, rent and tax are all that person's share.
        let worth = shown.compactMap { p in (p.value ?? p.cost).map { (p, $0 * p.share(for: app.person)) } }
        let unknown = shown.count - worth.count
        let total = worth.map(\.1).reduce(0, +)
        let paid = shown.compactMap { p in p.cost.map { $0 * p.share(for: app.person) } }.reduce(0, +)
        let rent = shown.compactMap { p in p.rentMonthly.map { $0 * p.share(for: app.person) } }.reduce(0, +)
        let tax = shown.compactMap { p in p.propertyTaxYearly.map { $0 * p.share(for: app.person) } }.reduce(0, +)
        return HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                TileHeader(icon: "prop", title: "What each is worth")
                AmountBars(items: worth.map { p, v in
                    AmountBars.Item(id: p.id, label: p.name, personId: nil, amount: v, fill: (p.rentMonthly ?? 0) > 0 ? .lime : .navy)
                })
                HStack(spacing: 14) { Legend(fill: .lime, text: "Rented out"); Legend(fill: .navy, text: "Not rented") }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
            VStack(alignment: .leading, spacing: 14) {
                TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                PlainLine(icon: "prop", text: "\(Money.full(total)) in \(worth.count) propert\(worth.count == 1 ? "y" : "ies")"
                    + (paid > 0 ? ", bought for \(Money.full(paid))." : ".")
                    + (unknown > 0 ? " \(unknown) more \(unknown == 1 ? "has" : "have") no value entered yet." : ""))
                if rent > 0 { PlainLine(icon: "plus", text: "\(Money.full(rent)) a month comes in as rent, \(Money.full(rent * 12)) a year.") }
                if tax > 0 { PlainLine(icon: "clock", text: "Property tax is \(Money.full(tax)) a year.") }
                PlainLine(icon: "chartUp", text: "What each is worth is your own estimate. Update it when you hear what nearby homes sell for.")
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func card(_ p: Property) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconBox(name: "prop", fill: .navy, size: 40, radius: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name).font(.tsp(16, 800)).lineLimit(1)
                    HStack(spacing: 6) {
                        Chip(text: p.kind.capitalized, size: 11)
                        if let c = p.city { Text(c).font(.small).foregroundStyle(Color.muted) }
                    }
                }
                Spacer()
            }
            Text((p.value ?? p.cost).map { Money.full($0) } ?? "Value not known").font(.cardNumber)
            HStack(spacing: 8) {
                if let v = p.value, let c = p.cost, c > 0 { ChangeChip(amount: v - c) }
                if let r = p.rentMonthly, r > 0 { Chip(text: "Rent \(Money.short(r))", fill: .lime, size: 11) }
                if let t = p.taxDue, let d = Dates.daysBetween(Dates.today(), t), d <= 30 { Chip(text: "Tax due", fill: .coral, size: 11) }
            }
            HStack(spacing: 6) {
                ForEach(p.owners ?? [], id: \.personId) { o in
                    Text("\(app.label(for: o.personId)) \(Money.shareText(o.share, digits: 2))%").font(.tsp(11, 700)).foregroundStyle(Color.muted)
                        .padding(.horizontal, 6).padding(.vertical, 1).overlay(Capsule().strokeBorder(Color.line, lineWidth: 1.5))
                }
                Spacer()
                AsOf(date: p.valueDate)
            }
        }
        .card(padding: 16)
        .contentShape(Rectangle())
        .hoverable(.tile).onTapGesture { app.openProperty = p.id }
    }
}

/// One property: details, owners, value, rent, tax, loan and papers.
struct PropertyDetailView: View {
    @EnvironmentObject var app: AppState
    let propertyId: Int
    @State private var property: Property?
    @State private var papers: [PropertyPaper] = []
    @State private var loans: [Loan] = []
    @State private var editing: EditTarget?
    @State private var editingOwners = false
    @State private var importing = false
    @State private var why: [MemoryPage.Item] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Button { app.openProperty = nil } label: { HStack { Icon(name: "left", size: 16); Text("Properties") } }.buttonStyle(.smallPlain)
                Text(property?.name ?? "").font(.pageTitle)
                Spacer()
                Button { if let p = property { editing = EditTarget(recordId: p.id, values: EditValues.from(p)) } } label: {
                    HStack { Icon(name: "edit", size: 16); Text("Edit") }
                }.buttonStyle(.plainButton)
            }
            if let p = property {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { IconBox(name: "prop", fill: .lime); Text("Worth now").font(.tileTitle); Spacer(); AsOf(date: p.valueDate, onDark: true) }
                        Text((p.value ?? p.cost).map { Money.full($0) } ?? "Value not known").font(.hero).kerning(-1.2).lineLimit(1).minimumScaleFactor(0.5)
                        HStack(spacing: 8) {
                            if let c = p.cost { Chip(text: "Paid \(Money.short(c))", fill: .navy, textColor: .paper, border: .paper) }
                            if let v = p.value, let c = p.cost, c > 0 { ChangeChip(amount: v - c) }
                        }
                    }
                    .foregroundStyle(Color.paper)
                    .tile(.navy, padding: 20)
                    VStack(alignment: .leading, spacing: 10) {
                        TileHeader(icon: "people", title: "Owners") {
                            Button("Change") { editingOwners = true }.buttonStyle(.smallPlain)
                        }
                        if (p.owners ?? []).isEmpty { Text("Not set yet").font(.small).foregroundStyle(Color.muted) }
                        ForEach(p.owners ?? [], id: \.personId) { o in
                            HStack { Text(app.label(for: o.personId)).font(.bodyStrong); Spacer(); Text("\(Money.shareText(o.share, digits: 2))%").font(.tsp(14, 800)) }
                        }
                    }
                    .tile()
                    .frame(width: 300)
                }
                if !why.isEmpty { WhyBox(items: why) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 20)], spacing: 20) {
                    detail("Kind", p.kind.capitalized, "prop")
                    detail("City", p.city ?? "—", "globe")
                    detail("Area", p.area.map { "\(Money.units($0)) \(p.areaUnit ?? "")" } ?? "—", "hold")
                    detail("Bought", p.boughtOn.map { Dates.short($0) } ?? "—", "cal")
                    detail("Rent a month", p.rentMonthly.map { Money.full($0) } ?? "None", "moneyIn")
                    detail("Tenant", p.tenant ?? "—", "person")
                    detail("Property tax a year", p.propertyTaxYearly.map { Money.full($0) } ?? "—", "doc")
                    detail("Tax due", p.taxDue.map { Dates.short($0) } ?? "—", "cal")
                }
                if let address = p.address, !address.isEmpty {
                    HStack(alignment: .top) { IconBox(name: "home", fill: .paper, size: 32, radius: 9); Text(address).font(.body) }.tile()
                }
                VStack(alignment: .leading, spacing: 6) {
                    TileHeader(icon: "loan", title: "Loan", iconFill: .coral).padding(.bottom, 6)
                    if loans.isEmpty { Text("No loan linked. Link one from the Loans page.").font(.small).foregroundStyle(Color.muted) }
                    ForEach(loans) { l in
                        ListRow {
                            Text(l.lender).font(.bodyStrong); Spacer()
                            if let e = l.emi { Chip(text: "\(Money.full(e)) a month", size: 11) }
                            Text(Money.full(l.outstanding)).font(.tsp(14, 800))
                        }
                    }
                }.tile()
                VStack(alignment: .leading, spacing: 6) {
                    TileHeader(icon: "folder", title: "Papers") {
                        Button { importing = true } label: { HStack { Icon(name: "plus", size: 14); Text("Add papers") } }.buttonStyle(.smallPrimary)
                    }.padding(.bottom, 6)
                    if papers.isEmpty { Text("Keep sale deeds, tax receipts and agreements here. They stay on this Mac.").font(.small).foregroundStyle(Color.muted) }
                    ForEach(papers) { paper in
                        ListRow {
                            Icon(name: "doc", size: 18)
                            Text(paper.title).font(.bodyStrong)
                            Text(paper.fileName ?? "").font(.small).foregroundStyle(Color.muted).lineLimit(1)
                            Spacer()
                            Button("Open") { open(paper) }.buttonStyle(.smallPlain)
                            Button { app.perform("Removed") { try await app.store.remove("property_papers", id: paper.id, label: "Remove paper") } } label: {
                                Icon(name: "trash", size: 14)
                            }.buttonStyle(.smallPlain)
                        }
                    }
                }.tile()
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.property, id: t.recordId, values: t.values).environmentObject(app) }
        .sheet(isPresented: $editingOwners) {
            if let p = property { OwnersSheet(property: p).environmentObject(app) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            app.perform("Papers added") {
                for url in urls {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let added = try await app.engine.reader.add(fileAt: url, source: "upload", docType: "paper")
                    try await app.store.add("property_papers", ["property_id": .number(Double(propertyId)), "document_id": .number(Double(added.id)),
                                                                "title": .string(url.deletingPathExtension().lastPathComponent)], label: "Add paper")
                }
            }
        }
        // Also when the page moves straight to another property. Everything is shown together once it has all loaded, and
        // a load overtaken by a newer one shows nothing, so one property's notes never show under another's name.
        .task(id: "\(app.refresh)-\(propertyId)") {
            let found = (try? await app.store.properties())?.first { $0.id == propertyId }
            let paperList = (try? await app.store.papers(property: propertyId)) ?? []
            let loanList = ((try? await app.store.loans(person: nil)) ?? []).filter { $0.propertyId == propertyId }
            let notes = await WhyBox.notes(app, NoteLink(.property, propertyId))
            guard !Task.isCancelled else { return }
            property = found
            papers = paperList
            loans = loanList
            why = notes
        }
    }

    func detail(_ label: String, _ value: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            IconBox(name: icon, fill: .paper, size: 32, radius: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.small).foregroundStyle(Color.muted)
                Text(value).font(.bodyStrong).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .card(padding: 12)
    }

    func open(_ paper: PropertyPaper) {
        Task {
            guard let docId = paper.documentId, let doc = try? await app.store.document(docId) else { return }
            NSWorkspace.shared.open(app.engine.reader.storedURL(doc))
        }
    }
}

struct OwnersSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let property: Property
    @State private var shares: [Int: String] = [:]
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Who owns \(property.name)").font(.tsp(22, 800))
            Text("Give each owner a share. Leave blank for people who don't own it.").font(.small).foregroundStyle(Color.muted)
            ForEach(app.people) { p in
                HStack {
                    Text(p.label).font(.bodyStrong).frame(width: 120, alignment: .leading)
                    TSPTextField(placeholder: "%", text: Binding(get: { shares[p.id] ?? "" }, set: { shares[p.id] = $0 })).frame(width: 100)
                    Text("%").font(.bodyStrong)
                }
            }
            if let problem { Text(problem).font(.small).padding(8).outlined(10, fill: .coral) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.plainButton)
                Button("Save") {
                    do {
                        // Nothing changed: nothing is written, so a share stays exactly as saved and History gets no
                        // empty "Change owners".
                        if let owners = try PropertyOwner.owners(from: shares, saved: property.owners ?? []) {
                            app.perform("Owners saved") { try await app.store.setPropertyOwners(property.id, owners: owners) }
                        } else {
                            app.show("No change to the owners")
                        }
                        dismiss()
                    } catch {
                        problem = error.localizedDescription
                    }
                }.buttonStyle(.primary)
            }
        }
        .padding(24).frame(width: 440).background(Color.paper)
        .onAppear {
            // The exact saved share (12.5, not 13), so saving unchanged moves nothing between people.
            shares = PropertyOwner.boxes(for: property.owners ?? [])
            if property.owners?.isEmpty ?? true, app.people.count == 1 { shares[app.people[0].id] = "100" }
        }
    }
}
