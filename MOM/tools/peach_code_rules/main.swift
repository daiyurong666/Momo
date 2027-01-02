import Foundation

// 上游 Peach v0.65.0 番号规则移植回归集（纯 Foundation，不依赖 UIKit/Combine/网络）。
var pass = 0
var fail = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { pass += 1 } else { fail += 1; print("FAIL \(msg)") }
}
func checkEq(_ got: String?, _ want: String?, _ msg: String) {
    if got == want { pass += 1 } else { fail += 1; print("FAIL \(msg): got [\(got ?? "nil")] want [\(want ?? "nil")]") }
}

@main struct PeachCodeRulesRegression {
    static func main() {
        let fileCases: [(String, String?)] = [
            ("ABP-123.mp4", "ABP-123"),
            ("ABP-123-C.mp4", "ABP-123"),
            ("ADN-516C.mp4", "ADN-516"),
            ("ABP123.mp4", "ABP-123"),
            ("092415_001.mp4", "092415_001"),
            ("092415-001.mp4", "092415-001"),
            ("MKBD-S118.mp4", "MKBD-S118"),
            ("heyzo_hd_1031_full.mp4", "HEYZO-1031"),
            ("heyzo_hd_707_full.mp4", "HEYZO-0707"),
            ("n1025_rena_yamamoto.wmv", "n1025"),
            ("red-123.mp4", "red-123"),
            ("FC2-PPV-1812235.mp4", "FC2-PPV-1812235"),
            ("FC2-1812235 title.mp4", "FC2-PPV-1812235"),
            ("hhd800.com@ABW-132.mp4", "ABW-132"),
            ("[98t.tv][98t.tv]ABW-251.mp4", "ABW-251"),
            ("www.98T.la@ABW-358-U.mp4", "ABW-358"),
            ("ABP-762-fuckbe.com.mp4", "ABP-762"),
            ("WAAA-415-UNCENSORED-nyap2p.com.mp4", "WAAA-415"),
            ("MIAA-636-C_X1080X.mp4", "MIAA-636"),
            ("SNOS-205-C.H265.mp4", "SNOS-205"),
            ("SNOS-124.restored.H265.mp4", "SNOS-124"),
            ("ABC-199_AI.mp4", "ABC-199"),
            ("ABW-358-CD1 片名.mp4", "ABW-358"),
            ("MIDA-574.restored_prob4.mp4", "MIDA-574"),
            ("SONE-054_000.mp4", "SONE-054"),
            ("hhd800.com@SSIS-549-C_X1080X.mp4", "SSIS-549"),
            ("VIDEO-2022.mp4", nil),
            ("hhd800.mp4", nil),
            ("hhd800.com", nil),
            ("www.98t.la", nil),
            ("IBW-483z.mp4", "IBW-483Z"),
            ("IBW-483.mp4", "IBW-483"),
            ("259LUXU-1004.mp4", "259LUXU-1004"),
            ("107STARS-325.mp4", "107STARS-325"),
            ("300MIUM-698.mp4", "300MIUM-698"),
            ("0112ABP123-h264.mp4", "ABP-123"),
            ("S2MCR-08.mp4", "S2MCR-08"),
            ("S2M-009.mp4", "S2M-009"),
            ("ABP-123 中文字幕.mp4", "ABP-123"),
            ("DorcelClub.24.12.02.Christy.White.XXX.1080p.mp4", nil),
            ("abp762-1.mp4", "ABP-762"),
            ("[98t.tv]T38-076.mp4", "T38-076"),
            ("Tokyo-Hot n0646 HD.wmv", "n0646"),
            ("1pondo-092415_001-FHD.mp4", "092415_001"),
            ("Mos-101.mp4", "MOS-101"),
            ("[K-MIB]NOAH-101(NOAH)(1).mp4", "NOAH-101"),
            // 真机日志 2026-12-28 中“无法从文件名识别番号”的样本（myfans 无番号，保持 nil）。
            ("98T@SPSF-93_LTX.mp4", "SPSF-093"),
            ("98T@300MAAN-638_LTX.mp4", "300MAAN-638"),
            ("www.98T.la@www.98t.la@[myfans]ユニハロ帰りにコスプレ着衣お泊まり[マイファンズ]_jasna-ltx_wm.mp4", nil),
            ("hhd800.com@snos00213hhb_60fps_restored.mp4", "SNOS-213"),
            ("hhd800.com@1start00477hhb_restored.mp4", "START-477"),
            ("hhd800.com@achj00005hhb_restored.mp4", "ACHJ-005"),
            ("www.98T.laSNOS-161_LTX.mp4", "SNOS-161"),
            ("hhd800.com@sone00290_4K60fps_restored.mp4", "SONE-290"),
            ("www.98T.laMIAB-043_restored.mp4", "MIAB-043"),
            ("www.98T.laIPX-954パンスト美脚でシャイなチ○ポを誘惑する美人女教師のわいせつ個人授業明里つむぎ_restored_wm.mp4", "IPX-954"),
            ("www.98T.laipx-724_LXT.mp4", "IPX-724"),
            ("1sdsi00004hhb_LTX.mp4", "SDSI-004"),
            // 错拆修复：版本号粘在番号后，仍应回到真实番号。
            ("www.98T.la@HMN-7880.11.2LtX.mp4", "HMN-788"),
            ("www.98T.la@IPZZ-06111.2LTX.mp4", "IPZZ-611"),
            // 负向保护：正常 4/5 位番号不因 .2LTX 被误截。
            ("HODV-21890.2LTX.mp4", "HODV-21890"),
        ]
        for (name, want) in fileCases {
            checkEq(PeachCodeRules.releaseCodeFromFilename(name), want, "file \(name)")
        }
        let textCases: [(String, String?)] = [
            ("FC2-PPV-2909046", "FC2-PPV-2909046"),
            ("fc2802296", "FC2-PPV-802296"),
            ("FC-437689", "FC2-PPV-437689"),
            ("092415_001", "092415_001"),
            ("HHD800", nil),
            ("hhd800.com", nil),
            ("MKBD-S94", "MKBD-S94"),
            ("MKD-S94", "MKD-S94"),
            ("S2M-009", "S2M-009"),
            ("ABW-123-C", "ABW-123"),
            ("ADN-516C", "ADN-516"),
            ("HMN-7880.11.2LtX", "HMN-788"),
            ("IPZZ-06111.2LTX", "IPZZ-611"),
        ]
        for (text, want) in textCases {
            checkEq(PeachCodeRules.releaseCodeFromText(text), want, "text \(text)")
        }
        let keyCases: [(String, String)] = [
            ("abp123", "ABP-123"),
            ("LAF-41", "LAF-041"),
            ("heyzo-707", "HEYZO-0707"),
            ("MCDV-24", "MCDV-24"),
            ("MCDV-024", "MCDV-024"),
            ("FC2-1812235", "FC2-PPV-1812235"),
            ("n1025", "n1025"),
            ("092415_001", "092415_001"),
            ("SSIS-0001", "SSIS-001"),
            ("S2MCR-008", "S2MCR-08"),
        ]
        for (raw, want) in keyCases {
            checkEq(PeachCodeRules.normaliseCodeKey(raw), want, "key \(raw)")
        }
        let identityCases: [(String, String)] = [
            ("H_123ABW-001", "ABW-001"),
            ("259LUXU-1004", "LUXU-1004"),
            ("107STARS-325", "STARS-325"),
            ("FC2-PPV-1812235", "FC2-1812235"),
            ("092415_001", "092415_001"),
            ("092415-001", "092415-001"),
            ("DorcelClub.24.12.02.Christy.White.XXX.1080p.HEVC.x265.PRT.mp4", "DORCELCLUB.2024-12-02"),
        ]
        for (raw, want) in identityCases {
            checkEq(PeachCodeRules.releaseIdentity(raw), want, "identity \(raw)")
        }
        check(PeachCodeRules.sameReleaseCode("259LUXU-1004", "LUXU-1004"), "alias 259LUXU")
        check(!PeachCodeRules.sameReleaseCode("390JAC-040", "JAC-040"), "not alias 390JAC")
        check(PeachCodeRules.sameReleaseCode("107STARS-325", "STARS-325"), "store prefix")
        check(PeachCodeRules.sameReleaseCode("FC2-PPV-1812235", "FC2-1812235"), "fc2 bare")
        check(PeachCodeRules.sameReleaseCode("092415_001", "092415001"), "date compact")
        check(!PeachCodeRules.sameReleaseCode("092415_001", "092415-001"), "date separator distinct")
        check(PeachCodeRules.codeQueryVariants("259LUXU-1004").contains("LUXU-1004"), "query prefix strip")
        check(PeachCodeRules.codeQueryVariants("LUXU-1004").contains("259LUXU-1004"), "query prefix add")
        check(!PeachCodeRules.codeQueryVariants("092415_001").contains("092415-001"), "query date no swap")
        check(PeachCodeRules.isJavCode("ABW-232"), "isJav ABW")
        check(PeachCodeRules.isJavCode("259LUXU-1468"), "isJav 259LUXU")
        check(!PeachCodeRules.isJavCode("HHD800"), "isJav HHD800")
        check(PeachCodeRules.isFC2Code("FC2-PPV-1234567"), "isFC2")
        check(PeachCodeRules.isDateStyle("092415_001"), "isDate")
        check(PeachCodeRules.tokyoHotCode("n0646") == "n0646", "tokyo n0646")
        check(PeachCodeRules.tokyoHotCode("red_123") == "red-123", "tokyo red")
        check(PeachCodeRules.isKoreanMibCode("NOAH-101"), "kmib NOAH")
        check(!PeachCodeRules.isKoreanMibCode("AAAA-101"), "kmib rejects AAAA")
        check(PeachCodeRules.validateProviderCode("ADN-516C") == nil, "validate blocks suffix")
        check(PeachCodeRules.validateProviderCode("ABW-132") == "ABW-132", "validate ok")
        check(PeachCodeRules.validateProviderCode("n1025") == "n1025", "validate tokyo")
        check(PeachCodeRules.validateProviderCode("https://example.com/ABW-132") == nil, "validate blocks URL")
        check(!PeachCodeRules.scrapesAsJav(code: "SUMWALL-095", creator: "sunwall95"), "creator gate block")
        check(PeachCodeRules.scrapesAsJav(code: "259LUXU-1004", creator: "someone"), "creator gate allows amateur shape")
        check(PeachCodeRules.scrapesAsJav(code: "ABW-132", studio: "Some"), "creator gate with studio")
        let custom = PeachCodeRules.releaseCodeFromFilename("[URL]2024-abc123_片名.mp4[/URL].mp4", patterns: [#"^2024-(?<code>[a-z]+\d+)_"#, #"\{(\w+-\d+)\}"#])
        checkEq(custom, "ABC-123", "custom named pattern + URL wrapper")
        checkEq(PeachCodeRules.releaseCodeFromFilename("片名 {SSIS-001}.mp4", patterns: [#"\{(\w+-\d+)\}"#]), "SSIS-001", "custom numeric pattern")
        checkEq(PeachCodeRules.releaseCodeFromFilename("番号{MKBD-S94}.mp4", patterns: [#"番号\{(?<code>[^}]+)\}"#]), "MKBD-S94", "custom kirari override")
        check(PeachCodeRules.codePatternValidationMessage([#"\[(?<code>[A-Z]+-\d+)\]"#]) == nil, "custom pattern valid")
        check(PeachCodeRules.codePatternValidationMessage(["("]) != nil, "custom pattern invalid")
        check(PeachCodeRules.normaliseCodePatternList(["  ABW-\\d+  ", "", "ABW-\\d+"]).count == 2, "custom blank filter")
        check(PeachCodeRules.releaseCodeFromProduct("ABW-123C") == "ABW-123C", "product code")
        check(PeachCodeRules.releaseCodeFromProduct("ABW-123.mp4") == "ABW-123", "product strips extension")

        print("PeachCodeRules 回归：\(pass) 通过 / \(fail) 失败")
        if fail > 0 { exit(1) }
    }
}