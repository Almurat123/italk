import Foundation
import AgentRuntime
import Contacts

enum PeopleSkills {
    static var keys: [CNKeyDescriptor] { [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                                          CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactBirthdayKey] as [CNKeyDescriptor] }

    static func contactJSON(_ c: CNContact, full: Bool) -> JSONValue {
        let name = [c.familyName, c.givenName].joined().isEmpty ? c.organizationName : (c.familyName + c.givenName)
        var o: [String: JSONValue] = ["id": .string(c.identifier), "name": .string(name)]
        if !c.nickname.isEmpty { o["nickname"] = .string(c.nickname) }
        if !c.organizationName.isEmpty { o["organization"] = .string(c.organizationName) }
        o["phones"] = .array(c.phoneNumbers.prefix(full ? 6 : 2).map { p in
            // IT-1222: system labels have stable identifiers. Preserve custom labels.
            let raw = p.label ?? ""
            let chinese = [CNLabelHome: "住宅", CNLabelWork: "工作", CNLabelOther: "其他",
                           CNLabelPhoneNumberMobile: "手机", CNLabelPhoneNumberMain: "主要", CNLabelPhoneNumberWorkFax: "工作传真",
                           CNLabelPhoneNumberHomeFax: "住宅传真", CNLabelPhoneNumberPager: "寻呼机"]
            let english = [CNLabelHome: "Home", CNLabelWork: "Work", CNLabelOther: "Other",
                           CNLabelPhoneNumberMobile: "Mobile", CNLabelPhoneNumberMain: "Main", CNLabelPhoneNumberWorkFax: "Work fax",
                           CNLabelPhoneNumberHomeFax: "Home fax", CNLabelPhoneNumberPager: "Pager"]
            let locale = ToolLanguage.current
            let label = locale.hasPrefix("zh") ? chinese[raw] : (locale.hasPrefix("en") ? english[raw] : nil)
            let fallback = raw.hasPrefix("_$!") ? CNLabeledValue<NSString>.localizedString(forLabel: raw) : raw
            return .object(["label": .string(label ?? fallback), "number": .string(p.value.stringValue)])
        })
        if full {
            o["emails"] = .array(c.emailAddresses.prefix(4).map { .string($0.value as String) })
            if let b = c.birthday, let m = b.month, let d = b.day { o["birthday"] = .string("\(m)月\(d)日") }
        }
        return .object(o)
    }

    static let search = FnTool(ToolSpec(name: "contacts_search", description: "按姓名、昵称、单位或电话查找联系人", parameters: [
        "query": ParamSpec(.string, "姓名/昵称/单位/电话", maxLength: 60),
        "details": ParamSpec(.boolean, "包含邮箱和生日", required: false)
    ], permission: .readOnly, capability: .contacts, systemPermission: .contacts, dataClass: .personal)) { a, _ in
        guard let q = a.str("query") else { throw fail("缺少查找内容") }
        let store = CNContactStore()
        var found: [CNContact] = []
        let digits = q.filter(\.isNumber)
        if digits.count >= 4 {
            found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: digits)), keysToFetch: keys)
        }
        if found.isEmpty { found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: q), keysToFetch: keys) }
        if found.isEmpty {
            // Nickname / organization / reversed Chinese name order: scan (bounded).
            let req = CNContactFetchRequest(keysToFetch: keys)
            var n = 0
            try store.enumerateContacts(with: req) { c, stop in
                n += 1; if n > 5000 { stop.pointee = true }
                if (c.familyName + c.givenName).contains(q) || c.nickname.contains(q) || c.organizationName.contains(q) { found.append(c); if found.count >= 10 { stop.pointee = true } }
            }
        }
        let shown = Array(found.prefix(10))
        var facts: [ToolOutput.Fact] = [
            .init("__card", "contacts"),
            .init("count", "\(shown.count)"),
        ]
        for (idx, c) in shown.prefix(4).enumerated() {
            let fullName = (c.familyName + c.givenName).isEmpty ? c.organizationName : "\(c.familyName)\(c.givenName)"
            let name = fullName.replacingOccurrences(of: "|", with: " ")
            let org = c.organizationName.replacingOccurrences(of: "|", with: " ")
            let phone = (c.phoneNumbers.first?.value.stringValue ?? "").replacingOccurrences(of: "|", with: " ")
            let email = ((c.emailAddresses.first?.value as String?) ?? "").replacingOccurrences(of: "|", with: " ")
            facts.append(.init("c\(idx)", "\(name)|\(org)|\(phone)|\(email)"))
        }
        return ToolOutput(value: .object(["contacts": .array(shown.map { contactJSON($0, full: a.flag("details") == true) })]),
                          summary: "找到 \(shown.count) 位联系人", facts: facts)
    }

    static func create(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "contacts_create", description: "拉起 iPhone 原生「通讯录」新建联系人弹窗并预填好姓名、电话、邮箱与单位，由用户亲自核对并点“完成”", parameters: [
            "givenName": ParamSpec(.string, "名", maxLength: 40),
            "familyName": ParamSpec(.string, "姓", required: false, maxLength: 40),
            "phone": ParamSpec(.string, "电话", required: false, maxLength: 30),
            "email": ParamSpec(.string, "邮箱", required: false, maxLength: 80),
            "organization": ParamSpec(.string, "单位", required: false, maxLength: 80)
        ], permission: .lowRiskAction, capability: .contacts, systemPermission: .contacts, dataClass: .personal, timeoutSeconds: 600)) { a, _ in
            guard let given = a.str("givenName") else { throw fail("缺少名字") }
            let family = a.str("familyName")
            let phone = a.str("phone")
            let email = a.str("email")
            let org = a.str("organization")
            let outcome = await ctx.presenter.presentNewContactEditor(
                givenName: given, familyName: family, phone: phone, email: email, organization: org
            )
            if outcome.status == "cancelled" {
                return ToolOutput(value: .object(["result": .string("cancelled")]), summary: "用户取消了新建联系人")
            }
            guard outcome.status == "saved" else {
                throw fail("当前无法拉起系统通讯录新建界面。")
            }
            let saved = outcome.contactId.flatMap { try? CNContactStore().unifiedContact(withIdentifier: $0, keysToFetch: keys) }
            let finalName = saved.map { ($0.familyName + $0.givenName).isEmpty ? $0.organizationName : ($0.familyName + $0.givenName) } ?? "\(family ?? "")\(given)"
            let finalOrg = (saved?.organizationName ?? org ?? "").replacingOccurrences(of: "|", with: " ")
            let finalPhone = (saved?.phoneNumbers.first?.value.stringValue ?? phone ?? "").replacingOccurrences(of: "|", with: " ")
            let finalEmail = ((saved?.emailAddresses.first?.value as String?) ?? email ?? "").replacingOccurrences(of: "|", with: " ")
            let contactVal: JSONValue = saved.map { contactJSON($0, full: true) } ?? .object(["name": .string(finalName)])
            return ToolOutput(
                value: .object(["contact": contactVal, "verified": .bool(true), "via": .string("native_sheet")]),
                summary: "已通过系统通讯录新建联系人「\(finalName)」",
                externalId: saved?.identifier ?? outcome.contactId,
                facts: [.init("__card", "contacts"), .init("count", "1"), .init("c0", "\(finalName.replacingOccurrences(of: "|", with: " "))|\(finalOrg)|\(finalPhone)|\(finalEmail)")]
            )
        }
    }

    static func message(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "message_compose", description: "给别人发短信/iMessage：打开编辑界面并填好收件人和内容，由用户亲自点发送。用户说“发短信/发消息给某人”时用它", parameters: [
            "recipients": ParamSpec(.array, "电话号码或邮箱（先用 contacts_search 查到）"),
            "body": ParamSpec(.string, "内容", maxLength: 1000)
        ], permission: .lowRiskAction, capability: .communication, dataClass: .personal, timeoutSeconds: 600)) { a, _ in
            let recipients = a.strings("recipients")
            let body = a.str("body") ?? ""
            let result = await ctx.presenter.composeMessage(recipients: recipients, body: body)
            let text = ["sent": "用户已发送", "cancelled": "用户取消了发送", "unavailable": "此设备不能发送短信"][result] ?? "发送失败"
            return ToolOutput(
                value: .object(["result": .string(result)]),
                summary: text,
                facts: [
                    .init("__card", "messages"),
                    .init("recipients", recipients.joined(separator: "、")),
                    .init("body", String(body.prefix(160))),
                    .init("status", result),
                ]
            )
        }
    }

    static func mail(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "mail_compose", description: "打开邮件编辑界面并填好收件人、主题和正文；由用户亲自发送", parameters: [
            "to": ParamSpec(.array, "收件人邮箱"),
            "subject": ParamSpec(.string, "主题", maxLength: 200),
            "body": ParamSpec(.string, "正文", maxLength: 5000)
        ], permission: .lowRiskAction, capability: .communication, dataClass: .personal, timeoutSeconds: 900)) { a, _ in
            let to = a.strings("to")
            let subject = a.str("subject") ?? ""
            let body = a.str("body") ?? ""
            let result = await ctx.presenter.composeMail(to: to, subject: subject, body: body)
            return ToolOutput(
                value: .object(["result": .string(result)]),
                summary: ["sent": "邮件已发送", "cancelled": "用户取消了邮件", "unavailable": "未设置邮件账户"][result] ?? "邮件未发送",
                facts: [
                    .init("__card", "mail"),
                    .init("to", to.joined(separator: "、")),
                    .init("subject", String(subject.prefix(100))),
                    .init("body", String(body.prefix(140))),
                    .init("status", result),
                ]
            )
        }
    }

    static func call(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "phone_call", description: "拨打电话或 FaceTime（需要用户确认；系统还会再次确认）", parameters: [
            "number": ParamSpec(.string, "电话号码或 FaceTime 账号", maxLength: 40),
            "facetime": ParamSpec(.boolean, "使用 FaceTime", required: false),
            "audioOnly": ParamSpec(.boolean, "FaceTime 语音", required: false)
        ], permission: .confirmBeforeAction, capability: .communication, dataClass: .personal),
        describe: { a in "\(a.flag("facetime") == true ? "FaceTime" : "拨打电话") \(a.str("number") ?? "")" }) { a, _ in
            guard let raw = a.str("number") else { throw fail("缺少号码") }
            let n = raw.filter { $0.isNumber || $0 == "+" || $0 == "@" || $0 == "." || $0.isLetter }
            let ft = a.flag("facetime") == true
            let audioOnly = a.flag("audioOnly") == true
            let scheme = ft ? (audioOnly ? "facetime-audio" : "facetime") : "tel"
            guard let url = URL(string: "\(scheme):\(n)") else { throw fail("号码无效") }
            let ok = await ctx.presenter.open(url)
            return ToolOutput(
                value: .object(["started": .bool(ok)]),
                summary: ok ? "已发起呼叫" : "无法发起呼叫",
                facts: [
                    .init("__card", "phone"),
                    .init("number", raw),
                    .init("kind", ft ? (audioOnly ? "facetime-audio" : "facetime") : "phone"),
                    .init("started", ok ? "1" : "0"),
                    .init("url", url.absoluteString),
                ]
            )
        }
    }
}
