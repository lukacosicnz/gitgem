@testable import DiffUI
import SwiftUI
import Testing

/// Shows how lines are colored: "«let»k x = «1»n" has a keyword and a number.
nonisolated func painted(_ lines: String..., as name: Language.Name) -> [String] { painted(lines, as: name) }
nonisolated func painted(_ lines: [String], as name: Language.Name, from start: Lexer.State = []) -> [String] {
    let lexer = Lexer(Language[name])
    var state = start
    return lines.map { line in
        let units = Array(line.utf16)
        var text = "", place = 0
        func add(_ range: Range<Int>) { text += String(decoding: units[range], as: UTF16.self) }
        for token in lexer.tokens(of: line, &state) {
            add(place..<token.range.lowerBound)
            text += "«"
            add(token.range)
            text += "»" + ["", "k", "s", "n", "t", "c"][Int(token.kind.rawValue)]
            place = token.range.upperBound
        }
        add(place..<units.count)
        return text
    }
}

@Suite struct LexerTests {
    @Test func swift() {
        #expect(painted("let count = max(1_000, 0xFF) // «a»", as: .swift) == ["«let»k count = max(«1_000»n, «0xFF»n) «// «a»»c"])
        #expect(painted("func title(in model: AppModel) -> String { model.rule(for: id) }", as: .swift) == ["«func»k title(in model: «AppModel»t) -> «String»t { model.rule(for: id) }"])
        #expect(painted("for name in names where name.isKnown { return .default }", as: .swift) == ["«for»k name «in»k names «where»k name.isKnown { «return»k .default }"])
        #expect(painted("@MainActor @discardableResult public func run() async throws", as: .swift) == ["«@MainActor»t «@discardableResult»k «public»k «func»k run() «async»k «throws»k"])
        #expect(painted("#if DEBUG", "0..<5", "print($0.first)", as: .swift) == ["«#if»k «DEBUG»t", "«0»n..<«5»n", "print($0.first)"])
        #expect(painted("let open = 1", "open class A {}", "x.open(b)", as: .swift) == ["«let»k open = «1»n", "«open»k «class»k «A»t {}", "x.open(b)"])
    }

    @Test func swiftStrings() {
        #expect(painted(#"let a = "x \(b + "y\"") z" + c"#, as: .swift) == [#"«let»k a = «"x \(»sb + «"y\"") z"»s + c"#])
        #expect(painted("let a = \"\"\"", "  let \"b\" \\(let", "  )", "  \"\"\" + c", as: .swift) == ["«let»k a = «\"\"\"»s", "«  let \"b\" \\(»s«let»k", "  «)»s", "«  \"\"\"»s + c"])
        #expect(painted(##"let a = #"a "b" \(c) \#(d)"# + 1"##, as: .swift) == [##"«let»k a = «#"a "b" \(c) \#(»sd«)"#»s + «1»n"##])
        #expect(painted("let a = \"open", "let b = 1", as: .swift) == ["«let»k a = «\"open»s", "«let»k b = «1»n"])
    }

    @Test func comments() {
        #expect(painted("a /* b", "/* c */ d", "e */ let", as: .swift) == ["a «/* b»c", "«/* c */ d»c", "«e */»c «let»k"])
        #expect(painted("a /* b", "/* c */ var", as: .csharp) == ["a «/* b»c", "«/* c */»c «var»k"])
        #expect(painted(#"var s = "/* no */ // no"; // yes"#, as: .csharp) == [#"«var»k s = «"/* no */ // no"»s; «// yes»c"#])
    }

    @Test func csharp() {
        #expect(painted("    public async Task<Quote> QuoteAsync(string model, int seconds)", as: .csharp) == ["    «public»k «async»k «Task»t<«Quote»t> «QuoteAsync»t(«string»k model, «int»k seconds)"])
        #expect(painted("if (quote.Age > 0.90m && hit is not null)", as: .csharp) == ["«if»k (quote.«Age»t > «0.90m»n && hit «is»k «not»k «null»k)"])
        #expect(painted(#"var key = $"price:{model.Id,8:0.00}:{{x}}";"#, as: .csharp) == [#"«var»k key = «$"price:{»smodel.«Id»t,«8»n«:0.00}:{{x}}"»s;"#])
        #expect(painted(#"var p = @"C:\"; var q = @"a ""b"" "#, #" c" + d;"#, as: .csharp) == [#"«var»k p = «@"C:\"»s; «var»k q = «@"a ""b"" »s"#, #"« c"»s + d;"#])
        #expect(painted(#"var j = $$""""#, #"  { "a": {{b}} }"#, #"  """;"#, as: .csharp) == [#"«var»k j = «$$"""»s"#, #"«  { "a": {{»sb«}} }»s"#, #"«  """»s;"#])
        #expect(painted("char c = '\\'', d = 'x'; #region", as: .csharp) == ["«char»k c = «'\\''»s, d = «'x'»s; #region"])
        #expect(painted("#region Don't", "public string Name { get; init; } = \"\";", as: .csharp) == ["«#region»k Don't", "«public»k «string»k «Name»t { «get»k; «init»k; } = «\"\"»s;"])
    }

    @Test func typescript() {
        #expect(painted("const type = a.default ?? { type: 1, in: 2 }; type B = keyof C", as: .typescript) == ["«const»k type = a.default ?? { type: «1»n, in: «2»n }; «type»k «B»t = «keyof»k «C»t"])
        #expect(painted("for (const type of types) switch (x) { default: return null }", as: .typescript) == ["«for»k («const»k type «of»k types) «switch»k (x) { «default»k: «return»k «null»k }"])
        #expect(painted("const s = `a ${b ? `c ${d}` : \"}\"} e` + f", as: .typescript) == ["«const»k s = «`a ${»sb ? «`c ${»sd«}`»s : «\"}\"} e`»s + f"])
        #expect(painted("const s = `a", "  ${b", "  } c`; let", as: .typescript) == ["«const»k s = «`a»s", "«  ${»sb", "  «} c`»s; «let»k"])
        #expect(painted("x = a / b / c; y = /[/\"]+/gi.test(z)", as: .typescript) == ["x = a / b / c; y = «/[/\"]+/gi»s.test(z)"])
        #expect(painted("const n: number = 60_000, m = 1e-3, $el = 10n", as: .typescript) == ["«const»k n: «number»t = «60_000»n, m = «1e-3»n, $el = «10n»n"])
    }

    @Test func jsx() {
        #expect(painted("  return <Button onClick={() => start(quote)} disabled>", "    Don't use this for free, {count} times", "  </Button>;", "const a = 1", as: .tsx)
            == ["  «return»k <«Button»t onClick={() => start(quote)} disabled>", "    Don't use this for free, {count} times", "  </«Button»t>;", "«const»k a = «1»n"])
        #expect(painted("return ok ? <><br/>if {`a ${b}`}</> : <div className=\"for\">in</div>", "if (a < b) return", as: .tsx)
            == ["«return»k ok ? <><«br»k/>if {«`a ${»sb«}`»s}</> : <«div»k className=«\"for\"»s>in</«div»k>", "«if»k (a < b) «return»k"])
        #expect(painted("const f = <T,>(x: T) => new Map<string, T>()", "const g = <T extends U>(x: T) => x", as: .tsx)
            == ["«const»k f = <«T»t,>(x: «T»t) => «new»k «Map»t<«string»t, «T»t>()", "«const»k g = <«T»t «extends»k «U»t>(x: «T»t) => x"])
        #expect(painted("<p>", "it's", "export const a = 1", as: .tsx) == ["<«p»k>", "it's", "«export»k «const»k a = «1»n"])
        #expect(painted("{list.map((x) => (", "  <li key={x}>{x} is in</li>", "))} for", as: .tsx) == ["{list.map((x) => (", "  <«li»k key={x}>{x} is in</«li»k>", "))} «for»k"])
    }

    @Test func json() {
        #expect(painted(#"{ "a b": "c\"d", "n": -1.5e3, "t": true } // x"#, as: .json) == [#"{ «"a b"»t: «"c\"d"»s, «"n"»t: -«1.5e3»n, «"t"»t: «true»k } «// x»c"#])
    }

    @Test func python() {
        #expect(painted("@dataclass(frozen=True)", "class A:  # it's", "    x: int = 3", as: .python) == ["«@dataclass»k(frozen=«True»k)", "«class»k «A»t:  «# it's»c", "    x: «int»t = «3»n"])
        #expect(painted("def f():", "    \"\"\"Say \"hi\"", "    for x\"\"\"", "    return r'\\d' + b\"x\"", as: .python) == ["«def»k f():", "    «\"\"\"Say \"hi\"»s", "«    for x\"\"\"»s", "    «return»k «r'\\d'»s + «b\"x\"»s"])
        #expect(painted("f\"{a!r:>{w}} {{b}} {c['d']}\" if x else y", as: .python) == ["«f\"{»sa!r«:>{w}} {{b}} {»sc[«'d'»s]«}\"»s «if»k x «else»k y"])
        #expect(painted("match = re.match(p, s)", "match x:", "type = 1", as: .python) == ["match = re.match(p, s)", "«match»k x:", "type = «1»n"])
    }

    @Test func goAndRust() {
        #expect(painted("s := `a", "\"b` + string(c) // x", as: .go) == ["s := «`a»s", "«\"b`»s + «string»t(c) «// x»c"])
        #expect(painted("fn f<'a>(x: &'a str, c: char) -> u8 { 'x'; '\\''; b'\\n' }", as: .rust) == ["«fn»k f<«'a»t>(x: &«'a»t «str»t, c: «char»t) -> «u8»t { «'x'»s; «'\\''»s; «b'\\n'»s }"])
        #expect(painted("let s = r#\"a \"b\"", " c\"# + 1u32; x.await?", as: .rust) == ["«let»k s = «r#\"a \"b\"»s", "« c\"#»s + «1u32»n; x.«await»k?"])
        #expect(painted("/* a /* b */ c */ #[derive(Debug)]", as: .rust) == ["«/* a /* b */ c */»c #[derive(«Debug»t)]"])
    }

    @Test func javaAndKotlin() {
        #expect(painted("@Override public String a() { return \"\"\"", "  \"x\" \"\"\"; }", as: .java) == ["«@Override»t «public»k «String»t a() { «return»k «\"\"\"»s", "«  \"x\" \"\"\"»s; }"])
        #expect(painted("val s = \"a ${if (b) \"c\" else d}\" by lazy {}", as: .kotlin) == ["«val»k s = «\"a ${»s«if»k (b) «\"c\"»s «else»k d«}\"»s «by»k lazy {}"])
    }

    @Test func cFamily() {
        #expect(painted("#include <stdio.h> // x", "  #define A 1'000", "uint32_t a = 0x1FUL;", as: .c) == ["«#include»k «<stdio.h>»s «// x»c", "  «#define»k «A»t «1'000»n", "«uint32_t»t a = «0x1FUL»n;"])
        #expect(painted("auto s = R\"x(a \")\"", " b)x\" + L'c';", as: .c) == ["«auto»k s = «R\"x(a \")\"»s", "« b)x\"»s + «L'c'»s;"])
        #expect(painted("@property (nonatomic, copy) NSString *name; x = @\"it's\"; [self a];", as: .objc) == ["«@property»k («nonatomic»k, copy) «NSString»t *name; x = «@\"it's\"»s; [«self»k a];"])
    }

    @Test func rubyAndPHP() {
        #expect(painted("validates :name, if: :ok?, class: \"a #{b[\"c\"]} d\"", as: .ruby) == ["validates «:name»s, if: «:ok»s?, class: «\"a #{»sb[«\"c\"»s]«} d\"»s"])
        #expect(painted("sql = <<~SQL + x", "  select 'a", "SQL", "end if a =~ /b\\/c/", as: .ruby) == ["sql = «<<~SQL»s + x", "«  select 'a»s", "«SQL»s", "«end»k «if»k a =~ «/b\\/c/»s"])
        #expect(painted("$class = new Foo; // a", "return $this->if(\"x $y {$z[1]}\");", as: .php) == ["$class = «new»k «Foo»t; «// a»c", "«return»k «$this»k->if(«\"x »s$y« {$»sz[«1»n]«}\"»s);"])
        #expect(painted("?><p class=\"a\">Hi <?= $x ?></p>", "<?php if ($a) { #[A]", as: .php) == ["«?>»k<«p»k «class»t=«\"a\"»s>Hi «<?=»k $x «?>»k</«p»k>", "«<?php»k «if»k ($a) { #[«A»t]"])
    }

    @Test func shell() {
        #expect(painted("if [ \"$a\" = 'it' ]; then echo do-it --for ${b:-c} # x", as: .shell) == ["«if»k [ «\"»s«$a»t«\"»s = «'it'»s ]; «then»k echo do-it --for «${b:-c}»t «# x»c"])
        #expect(painted("cat <<EOF > x", "  don't $x", "EOF", "fi", as: .shell) == ["cat «<<EOF»s > x", "«  don't $x»s", "«EOF»s", "«fi»k"])
        #expect(painted("x=\"$(basename \"$f\" .mov).mp4\"; echo $# a#b", as: .shell) == ["x=«\"$(»sbasename «\"»s«$f»t«\"»s .mov«).mp4\"»s; echo «$#»t a#b"])
        #expect(painted("echo it\\'s", "done", as: .shell) == ["echo it\\'s", "«done»k"])
    }

    @Test func sql() {
        #expect(painted("SELECT id, 'it''s' FROM \"Users\" -- x", "create table a (id uuid primary key, n int)", as: .sql) == ["«SELECT»k id, «'it''s'»s «FROM»k «\"Users\"»s «-- x»c", "«create»k «table»k a (id «uuid»t «primary»k «key»k, n «int»t)"])
    }

    @Test func styles() {
        #expect(painted(".card a:hover {", "  color: #fff; margin: -1.5rem 10%; /* a", "  */ background: url(https://a.b/c.png) !important;", "}", as: .scss)
            == [".card a:hover {", "  «color»t: «#fff»n; «margin»t: «-1.5rem»n «10%»n; «/* a»c", "«  */»c «background»t: url(https://a.b/c.png) «!important»k;", "}"])
        #expect(painted("@media (max-width: 600px) { $gap: 8px; // x", "a:hover,", "#main { --x: \"a\" }", as: .scss) == ["«@media»k (max-width: «600px»n) { «$gap»t: «8px»n; «// x»c", "a:hover,", "#main { «--x»t: «\"a\"»s }"])
    }

    @Test func html() {
        #expect(painted("<!-- a", "--> <a href=\"x", "y\" data-id=5 hidden>it's for &amp;</a><br/>", as: .html) == ["«<!-- a»c", "«-->»c <«a»k «href»t=«\"x»s", "«y\"»s «data-id»t=«5»s «hidden»t>it's for «&amp;»n</«a»k><«br»k/>"])
        #expect(painted("<script>let a = \"</b>\" // x</script><p>let</p>", "<style>", "a { color: red }", "</style>", as: .html)
            == ["<«script»k>«let»k a = «\"</b>\"»s «// x»c</«script»k><«p»k>let</«p»k>", "<«style»k>", "a { «color»t: red }", "</«style»k>"])
        #expect(painted("<p v-if=\"a\" @click=\"b\">{{ c ? 'd' : 1 }} if</p>", as: .vue) == ["<«p»k «v-if»t=«\"a\"»s «@click»t=«\"b\"»s>{{ c ? «'d'»s : «1»n }} if</«p»k>"])
        #expect(painted("{#if a}<b on:click={() => c(1)}>if</b>{/if}", as: .svelte) == ["{«#if»k a}<«b»k «on:click»t={() => c(«1»n)}>if</«b»k>{«/if»k}"])
        #expect(painted("{%- if a == 'b' -%}<i class=\"x {{ c | d: 1 }}\">{% endif %}", "{% schema %}", "{ \"name\": true }", "{% endschema %} if", as: .liquid)
            == ["{%- «if»k a == «'b'»s -%}<«i»k «class»t=«\"x »s{{ c | d: «1»n }}«\"»s>{% «endif»k %}", "{% «schema»k %}", "{ «\"name\"»t: «true»k }", "{% «endschema»k %} if"])
        #expect(painted("{% comment %} it's", "<b> {% endcomment %} <b>", as: .liquid) == ["{% «comment»k %}« it's»c", "«<b> {% endcomment»c %} <«b»k>"])
        #expect(painted("<?xml version=\"1.0\"?><key>if</key>", as: .xml) == ["<«?xml»k «version»t=«\"1.0\"»s?><«key»k>if</«key»k>"])
    }

    @Test func configuration() {
        #expect(painted("on:", "  - name: Build it's # x", "    run: |", "      echo: no", "", "      if", "    count: 12", "    ok: yes, it is: http://a#b", as: .yaml)
            == ["«on»t:", "  - «name»t: Build it's «# x»c", "    «run»t: «|»k", "«      echo: no»s", "", "«      if»s", "    «count»t: «12»n", "    «ok»t: yes, it is: http://a#b"])
        #expect(painted("a: [1, 'b', {c: no}] # x", "\"d e\": &f *g !Ref", "- 2026-12-26", "- 1.2.3", as: .yaml) == ["«a»t: [«1»n, «'b'»s, {«c»t: «no»k}] «# x»c", "«\"d e\"»t: «&f»t «*g»t «!Ref»t", "- «2026-12-26»n", "- 1.2.3"])
        #expect(painted("[package.\"a\"] # x", "name = \"b\" # c", "list = [1, true]", "text = '''", "x = 1", "'''", as: .toml)
            == ["«[package.\"a\"]»k «# x»c", "«name»t = «\"b\"»s «# c»c", "«list»t = [«1»n, «true»k]", "«text»t = «'''»s", "«x = 1»s", "«'''»s"])
        #expect(painted("FROM node:22 AS build", "RUN npm ci && \\", "    copy \"$A\"", "copy . .", as: .dockerfile) == ["«FROM»k node:22 «AS»k build", "«RUN»k npm ci && \\", "    copy «\"»s«$A»t«\"»s", "«copy»k . ."])
        #expect(painted("CC := gcc # x", "all: $(OBJ)", "\t$(CC) -o \"$@\"", "ifeq ($(A),1)", as: .makefile) == ["«CC »t:= gcc «# x»c", "«all»t: «$(OBJ)»t", "\t«$(CC)»t -o «\"»s«$@»t«\"»s", "«ifeq»k («$(A)»t,«1»n)"])
    }

    @Test func markdown() {
        #expect(painted("# Title", "1. Run `a b` or [c](d) it's", "> quote", "```swift", "let a = 1", "```", "let", as: .markdown)
            == ["«# Title»k", "«1.»k Run «`a b`»s or [c](«d»t) it's", "«> quote»c", "«```swift»s", "«let»k a = «1»n", "«```»s", "let"])
    }

    @Test func positionsCountUTF16() {
        #expect(painted("let 名 = \"🙂é\" + b // 🧑‍💻 x", "let c", as: .swift) == ["«let»k 名 = «\"🙂é\"»s + b «// 🧑‍💻 x»c", "«let»k c"])
    }

    @Test func knowsLanguagesByName() {
        let names: [(String, Language.Name?)] = [("a/B.swift", .swift), ("x.TSX", .tsx), ("Dockerfile", .dockerfile), ("api.Dockerfile", .dockerfile), ("Makefile", .makefile), (".env.local", .toml), ("a.csproj", .xml), ("Gemfile", .ruby), ("x.unknown", nil), ("LICENSE", nil)]
        for (path, name) in names { #expect(Language.of(path: path)?.name == name, "\(path)") }
        #expect(Language.of(path: "bin/setup", firstLine: "#!/usr/bin/env bash")?.name == .shell)
        #expect(Language.of(path: "bin/run", firstLine: "#!/usr/bin/env python3")?.name == .python)
    }

    @Test func tagsThatNothingClosesAreForgotten() {
        let lexer = Lexer(Language[.tsx])
        var state = Lexer.State(), deepest = 0
        for _ in 0..<1_000 {
            lexer.skip("  <p>", &state)
            deepest = max(deepest, state.count)
        }
        #expect(deepest == 100)
        // As deep as nobody nests by hand, and still known.
        #expect(painted(Array(repeating: "  <p>", count: 90) + ["  if"] + Array(repeating: "  </p>", count: 90) + ["  if"], as: .tsx).filter { $0.contains("if") } == ["  if", "  «if»k"])
    }

    @Test func colorsCodeOutsideOfADiff() {
        let code = "let größer = \"日本\" // 🙂\n\nif a { /* b\n c */ }", text = CodeText.colored(code, path: "a.swift")
        #expect(String(text.characters) == code)
        let colored = text.runs.compactMap { run in run.foregroundColor.map { (String(text[run.range].characters), $0) } }
        #expect(colored.map(\.0) == ["let", "\"日本\"", "// 🙂", "if", "/* b", " c */"])
        #expect(colored.map(\.1) == [TokenKind.keyword, .string, .comment, .keyword, .comment, .comment].map(\.tone.color))
        #expect(CodeText.colored(code, path: "a.unknown") == AttributedString(code))
    }

    @Test func colorsCRLFCodeOutsideOfADiff() {
        let code = "// comment\r\nlet a = 1\r\n", text = CodeText.colored(code, path: "a.swift")
        #expect(String(text.characters) == code)
        let colored = text.runs.compactMap { run in run.foregroundColor.map { (String(text[run.range].characters), $0) } }
        #expect(colored.map(\.0) == ["// comment", "let", "1"])
        #expect(colored.map(\.1) == [TokenKind.comment, .keyword, .number].map(\.tone.color))

        let script = "#!/usr/bin/env python3\r\n# note\r\nreturn 1\r\n", coloredScript = CodeText.colored(script, path: "run")
        let scriptRuns = coloredScript.runs.compactMap { run in run.foregroundColor.map { (String(coloredScript[run.range].characters), $0) } }
        #expect(scriptRuns.map(\.0).contains("return"))
    }

    @Test func rustLifetimesAndApostrophesDoNotSwallowFollowingByte() {
        #expect(painted("fn f<'a>(x: &'a/*c*/ str, y: &'b\"hi\")", as: .rust) == ["«fn»k f<«'a»t>(x: &«'a»t«/*c*/»c «str»t, y: &«'b»t«\"hi\"»s)"])
        #expect(painted("const s = `${don'}` + 1", as: .typescript) == ["«const»k s = «`${»sdon'«}`»s + «1»n"])
        #expect(painted("content: a'\"hi\";", as: .scss) == ["«content»t: a'«\"hi\"»s;"])
    }

    @Test func markdownFencedDockerAndMakefileStayInTheirGrammar() {
        #expect(painted("```dockerfile", "FROM node:22", "RUN npm ci", "COPY . .", "```", as: .markdown)
            == ["«```dockerfile»s", "«FROM»k node:«22»n", "«RUN»k npm ci", "«COPY»k . .", "«```»s"])
        #expect(painted("```makefile", "all: build", "build: src", "```", as: .markdown)
            == ["«```makefile»s", "«all»t: build", "«build»t: src", "«```»s"])
    }

    @Test func liquidSingleLineSchemaEndsOnSameLine() {
        #expect(painted("{% schema %}{\"a\":1}{% endschema %}<div>", "if", as: .liquid)
            == ["{% «schema»k %}{«\"a\"»t:«1»n}{% «endschema»k %}<«div»k>", "if"])
    }

    @Test func yamlUnmatchedCloseBracketDoesNotBreakLaterFlow() {
        #expect(painted("x: ] {a: 1}", as: .yaml) == ["«x»t: ] {«a»t: «1»n}"])
    }

    @Test func markdownFencedCSharpAndCppRecognizePunctuatedInfoStrings() {
        #expect(painted("```c#", "public async Task<string> Run() => $\"{x}\";", "```", as: .markdown)
            == ["«```c#»s", "«public»k «async»k «Task»t<«string»k> «Run»t() => «$\"{»sx«}\"»s;", "«```»s"])
        #expect(painted("```c++", "uint32_t x = 1;", "```", as: .markdown)
            == ["«```c++»s", "«uint32_t»t x = «1»n;", "«```»s"])
    }

    @Test func cppRawStringsRejectCharLiteralsAndInvalidDelimiters() {
        #expect(painted("R'a'; foo(1);", "int x = 2;", as: .c) == ["«R»t'a'; foo(«1»n);", "«int»k x = «2»n;"])
        #expect(painted("R\"hi\" + foo(1);", "int x = 2;", as: .c) == ["«R»t«\"hi\"»s + foo(«1»n);", "«int»k x = «2»n;"])
    }

    @Test func neverFailsOnBrokenCode() {
        var random = SystemRandomNumberGenerator()
        let parts = ["\"", "'", "`", "${", "}", "{", "(", ")", "<", ">", "</", "/*", "*/", "//", "#", "\"\"\"", "\\", "<<EOF", "EOF", "{%", "%}", "{{", "}}", "$", "@", "é", "🙂", " ", "a", "1", ".", ":", "script", "<script>", "```", "|", "-", "\t", "%w[", "R\"(", "r#\"", "?>", "<?php", "$\"", "\0"]
        for name in Language.Name.allCases {
            let lexer = Lexer(Language[name])
            for _ in 0..<60 {
                var state = Lexer.State()
                for _ in 0..<6 {
                    let line = (0..<Int.random(in: 0..<14, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined()
                    let tokens = lexer.tokens(of: line, &state)
                    #expect(tokens.allSatisfy { !$0.range.isEmpty && $0.range.upperBound <= line.utf16.count } && zip(tokens, tokens.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound }, "\(name): \(line)")
                }
            }
        }
    }
}
