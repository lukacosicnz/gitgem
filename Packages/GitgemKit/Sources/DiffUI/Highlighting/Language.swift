import Foundation

/// What the lexer has to know about a language.
nonisolated final class Language: Sendable {
    enum Name: String, CaseIterable, Sendable {
        case swift, csharp, typescript, tsx, json, python, go, rust, java, kotlin, c, objc, ruby, php, shell, sql, css, scss, html, xml, vue, svelte, liquid, liquidCode, yaml, toml, markdown, dockerfile, makefile, dart, graphql, proto, hcl, lua, plain
    }
    /// How its lines are read.
    enum Grammar: Sendable { case code, markup, styles, yaml, toml, markdown, docker, make }
    /// Peculiarities that no table can describe.
    struct Traits: OptionSet, Sendable {
        let rawValue: UInt32
        /// /a+b/ is a regular expression where a value is expected.
        static let regex = Traits(rawValue: 1 << 0)
        /// <Tag> is an element where a value is expected.
        static let jsx = Traits(rawValue: 1 << 1)
        /// Letters or signs in front of the quote belong to the string and change its rules.
        static let pythonStrings = Traits(rawValue: 1 << 2), rustStrings = Traits(rawValue: 1 << 3), cStrings = Traits(rawValue: 1 << 4), csharpStrings = Traits(rawValue: 1 << 5)
        /// $ is a letter.
        static let dollarNames = Traits(rawValue: 1 << 6)
        /// $name is a variable, whatever the name is.
        static let dollarVariables = Traits(rawValue: 1 << 7)
        /// A keyword stands by itself, with space or the end of a command around it, and # needs space before it.
        static let shellWords = Traits(rawValue: 1 << 8)
        /// Right before a colon a keyword is only a label or a key.
        static let labels = Traits(rawValue: 1 << 9)
        /// #if and #include.
        static let hashWords = Traits(rawValue: 1 << 10)
        /// @escaping and @Override.
        static let atWords = Traits(rawValue: 1 << 11)
        /// "key": gets another color than "value".
        static let keys = Traits(rawValue: 1 << 12)
        static let ignoresCase = Traits(rawValue: 1 << 13)
        /// :name
        static let symbols = Traits(rawValue: 1 << 14)
        /// <<END
        static let heredocs = Traits(rawValue: 1 << 15)
    }

    let name: Name, grammar: Grammar, lineComments: [[UInt8]], blockComment: (open: [UInt8], close: [UInt8])?, nestsComments: Bool, quotes: [Quote]
    /// Whether a word that starts with a capital letter is a type.
    let capitals: Bool
    private let traits: Traits, words: WordTable
    /// Bytes that a comment or a string can start with.
    private let starters: [Bool]

    init(_ name: Name, _ grammar: Grammar = .code, keywords: String = "", soft: String = "", types: String = "", comments: [String] = ["//"], block: (String, String)? = ("/*", "*/"), nests: Bool = false, quotes: [Quote] = [.double, .single], capitals: Bool = true, traits: Traits = []) {
        self.name = name
        self.grammar = grammar
        self.quotes = quotes
        self.capitals = capitals
        self.traits = traits
        words = WordTable(keywords: keywords, soft: soft, types: types)
        lineComments = comments.map { Array($0.utf8) }
        blockComment = block.map { (Array($0.0.utf8), Array($0.1.utf8)) }
        nestsComments = nests
        var starters = [Bool](repeating: false, count: 256)
        for first in (lineComments + [blockComment?.open ?? []] + quotes.map(\.open)).compactMap(\.first) { starters[Int(first)] = true }
        if traits.contains(.csharpStrings) { for byte in "$@".utf8 { starters[Int(byte)] = true } }
        if quotes.contains(where: \.hasHashes) { starters[Int(UInt8(ascii: "#"))] = true }
        self.starters = starters
    }

    func has(_ trait: Traits) -> Bool { traits.contains(trait) }
    func mayStart(with byte: UInt8) -> Bool { starters[Int(byte)] }
    func kind(ofWord hash: UInt64) -> WordTable.Kind? { words[hash] }

    struct Quote: Sendable {
        let open: [UInt8], close: [UInt8]
        /// It goes on in the next line.
        let spans: Bool
        /// A backslash takes away the next character's meaning.
        let escapes: Bool
        /// Two closing quotes in a row stand for one.
        let doubles: Bool
        /// What starts code inside of it: "${", "\(".
        let hole: [UInt8]
        /// Swift: as many # as it likes before and after it.
        let hasHashes: Bool

        init(_ open: String, _ close: String? = nil, spans: Bool = false, escapes: Bool = true, doubles: Bool = false, hole: String = "", hasHashes: Bool = false) {
            self.open = Array(open.utf8)
            self.close = Array((close ?? open).utf8)
            self.spans = spans
            self.escapes = escapes
            self.doubles = doubles
            self.hole = Array(hole.utf8)
            self.hasHashes = hasHashes
        }
        static let double = Quote("\""), single = Quote("'")
    }
}

/// The words of a language, by their hash. Looking one up takes no string and no allocation.
nonisolated struct WordTable: Sendable {
    enum Kind: UInt8, Sendable {
        case keyword = 1
        /// Only a keyword when another word, a string or a brace follows: `type Name`, but not `type = 1`.
        case soft
        case type
    }
    private var hashes: [UInt64], kinds: [UInt8], mask: Int

    init(keywords: String, soft: String, types: String) {
        let all = [(types, Kind.type), (soft, .soft), (keywords, .keyword)].flatMap { list, kind in list.split(separator: " ").map { (Self.hash($0.utf8), kind) } }
        var size = 16
        while size < all.count * 3 { size *= 2 }
        mask = size - 1
        hashes = Array(repeating: 0, count: size)
        kinds = Array(repeating: 0, count: size)
        for (hash, kind) in all {
            var slot = Int(truncatingIfNeeded: hash) & mask
            while hashes[slot] != 0, hashes[slot] != hash { slot = (slot + 1) & mask }
            hashes[slot] = hash
            kinds[slot] = kind.rawValue
        }
    }

    subscript(hash: UInt64) -> Kind? {
        var slot = Int(truncatingIfNeeded: hash) & mask
        while hashes[slot] != 0 {
            if hashes[slot] == hash { return Kind(rawValue: kinds[slot]) }
            slot = (slot + 1) & mask
        }
        return nil
    }

    static let seed: UInt64 = 0xcbf2_9ce4_8422_2325
    @inline(__always) static func mix(_ hash: UInt64, _ byte: UInt8) -> UInt64 {
        let mixed = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        return mixed ^ (mixed >> 32)
    }
    static func hash(_ word: some Sequence<UInt8>) -> UInt64 { word.reduce(seed, mix) }
}

// MARK: Which language a file is in

nonisolated extension Language {
    static subscript(_ name: Name) -> Language { all[name] ?? plain }

    /// nil: nothing to color.
    static func of(path: String, firstLine: String? = nil) -> Language? {
        let file = (path as NSString).lastPathComponent.lowercased()
        if let name = files[file] ?? extensions[(file as NSString).pathExtension] { return self[name] }
        if file.hasPrefix("dockerfile") || file.hasSuffix(".dockerfile") { return self[.dockerfile] }
        if file.hasPrefix(".env") { return self[.toml] }
        // Scripts often have no extension, but say at the top what runs them.
        guard let firstLine, firstLine.hasPrefix("#!") else { return nil }
        return interpreters.first { firstLine.contains($0.key) }.map { self[$0.value] }
    }

    private static let interpreters: [(key: String, value: Name)] = [("python", .python), ("ruby", .ruby), ("node", .typescript), ("bun", .typescript), ("deno", .typescript), ("tsx", .typescript), ("swift", .swift), ("php", .php), ("sh", .shell)]
    private static let files: [String: Name] = table([
        .dockerfile: "dockerfile containerfile", .makefile: "makefile gnumakefile justfile", .ruby: "gemfile rakefile podfile fastfile appfile matchfile brewfile vagrantfile",
        .json: ".prettierrc .eslintrc .babelrc .swcrc package.resolved composer.lock deno.lock flake.lock bun.lock", .shell: ".bashrc .zshrc .zprofile .zshenv .bash_profile .profile .envrc",
        .toml: "cargo.lock poetry.lock uv.lock pipfile .gitconfig .gitmodules .editorconfig .npmrc .yarnrc", .yaml: ".clang-format .clang-tidy podfile.lock", .markdown: "readme changelog",
    ])
    private static let extensions: [String: Name] = table([
        .swift: "swift swiftinterface", .csharp: "cs csx", .typescript: "ts mts cts", .tsx: "tsx js jsx mjs cjs", .json: "json jsonc json5 webmanifest xcstrings ipynb geojson map har lock", .python: "py pyi pyw", .go: "go mod", .rust: "rs", .java: "java groovy gradle",
        .kotlin: "kt kts", .c: "c cc cpp cxx hpp hxx hh inl ino metal glsl hlsl wgsl", .objc: "h m mm pch pbxproj xcconfig", .ruby: "rb rake gemspec podspec ru", .php: "php phtml", .shell: "sh bash zsh fish command ksh", .sql: "sql psql pgsql ddl", .css: "css", .scss: "scss sass less",
        .html: "html htm xhtml cshtml razor ejs hbs handlebars mustache njk jinja twig", .xml: "xml svg plist csproj vbproj fsproj props targets storyboard xib xcscheme xcworkspacedata entitlements config resx xaml xsd xsl rss nuspec", .vue: "vue", .svelte: "svelte astro", .liquid: "liquid",
        .yaml: "yml yaml", .toml: "toml ini cfg conf env properties", .markdown: "md mdx markdown mdc", .makefile: "mk mak", .dart: "dart", .graphql: "graphql gql", .proto: "proto prisma", .hcl: "tf tfvars hcl", .lua: "lua",
    ])
    private static func table(_ names: [Name: String]) -> [String: Name] {
        names.reduce(into: [:]) { all, entry in for word in entry.value.split(separator: " ") { all[String(word)] = entry.key } }
    }
}

// MARK: The languages

nonisolated extension Language {
    private static let plain = Language(.plain, comments: [], block: nil, quotes: [], capitals: false)
    private static let all = Dictionary(uniqueKeysWithValues: known.map { ($0.name, $0) })

    private static let scriptWords = "async await break case catch class const continue debugger default delete do else enum export extends false finally for function if implements import in instanceof interface let new null private protected public return static super switch this throw true try typeof undefined var void while with yield"
    private static let scriptSoft = "abstract accessor as asserts declare from get infer is keyof module namespace of out override readonly satisfies set type unique using"
    private static let scriptTypes = "any bigint boolean never number object string symbol unknown"
    private static let scriptQuotes = [Quote("`", spans: true, hole: "${"), .double, .single]
    private static let cWords = "alignas alignof asm auto bool break case catch char class co_await co_return co_yield concept const consteval constexpr constinit const_cast continue decltype default delete do double dynamic_cast else enum explicit export extern false float for friend goto if inline int long mutable namespace new noexcept nullptr operator private protected public register reinterpret_cast requires restrict return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile while wchar_t"

    private static let known: [Language] = [
        Language(.swift, keywords: "as async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is let nil nonisolated operator precedencegroup private protocol public repeat rethrows return self static struct subscript super switch throw throws true try typealias var where while associatedtype",
                 soft: "actor any borrowing consuming convenience didSet dynamic each final get indirect infix isolated lazy macro mutating nonmutating open override package postfix prefix required sending set some unowned weak willSet", nests: true,
                 quotes: [Quote("\"\"\"", spans: true, hole: "\\(", hasHashes: true), Quote("\"", hole: "\\(", hasHashes: true)], traits: [.regex, .labels, .hashWords, .atWords]),
        Language(.csharp, keywords: "abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double else enum event explicit extern false finally fixed float for foreach get goto if implicit in init int interface internal is lock long nameof namespace new nint nuint null object operator out override params private protected public readonly ref return sbyte sealed set short sizeof stackalloc static string struct switch this throw true try typeof uint ulong unchecked unsafe ushort using var virtual void volatile when where while with yield",
                 soft: "and dynamic from global not or orderby partial record required scoped select unmanaged", quotes: [Quote("\"", hole: "{"), Quote("\"", spans: true, escapes: false, doubles: true, hole: "{"), Quote("\"\"\"", spans: true, escapes: false, hole: "{"), .single], traits: [.csharpStrings, .labels, .hashWords]),
        Language(.typescript, keywords: scriptWords, soft: scriptSoft, types: scriptTypes, quotes: scriptQuotes, traits: [.regex, .labels, .dollarNames, .atWords]),
        Language(.tsx, keywords: scriptWords, soft: scriptSoft, types: scriptTypes, quotes: scriptQuotes, traits: [.regex, .labels, .dollarNames, .atWords, .jsx]),
        Language(.json, keywords: "true false null", quotes: [.double, .single], capitals: false, traits: [.keys]),
        Language(.python, keywords: "and as assert async await break class cls continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield", soft: "case match type",
                 types: "bool bytes complex dict float frozenset int list object set str tuple", comments: ["#"], block: nil,
                 quotes: [Quote("\"\"\"", spans: true), Quote("'''", spans: true), .double, .single, Quote("\"\"\"", spans: true, hole: "{"), Quote("'''", spans: true, hole: "{"), Quote("\"", hole: "{"), Quote("'", hole: "{")], traits: [.pythonStrings, .atWords]),
        Language(.go, keywords: "break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var",
                 types: "any bool byte comparable complex128 complex64 error float32 float64 int int16 int32 int64 int8 rune string uint uint16 uint32 uint64 uint8 uintptr", quotes: [Quote("`", spans: true, escapes: false), .double, .single]),
        Language(.rust, keywords: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self static struct super trait true type unsafe use where while yield", soft: "macro_rules union",
                 types: "bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize", nests: true, quotes: [Quote("\"", spans: true), .single], traits: [.rustStrings]),
        Language(.java, keywords: "abstract assert boolean break byte case catch char class const continue default def do double else enum extends false final finally float for goto if implements import instanceof int interface long native new null package private protected public return short static strictfp super switch synchronized this throw throws transient true try var void volatile while",
                 soft: "exports module non opens permits record requires sealed when yield", quotes: [Quote("\"\"\"", spans: true), .double, .single], traits: [.atWords]),
        Language(.kotlin, keywords: "abstract as break catch class companion constructor continue do else enum false finally for fun if import in init interface internal is lateinit null object operator override package private protected public return sealed super suspend this throw true try typealias typeof val var when while",
                 soft: "actual annotation by const crossinline data expect external final get infix inline inner noinline open out reified set tailrec value vararg where", nests: true, quotes: [Quote("\"\"\"", spans: true, escapes: false, hole: "${"), Quote("\"", hole: "${"), .single], traits: [.labels, .atWords]),
        Language(.c, keywords: cWords, soft: "final override import module", types: "size_t ssize_t ptrdiff_t", traits: [.cStrings, .hashWords]),
        Language(.objc, keywords: cWords + " id self super nil in instancetype nonatomic nullable nonnull", soft: "final override assign copy readonly readwrite strong weak import module", types: "size_t ssize_t ptrdiff_t BOOL YES NO NULL", quotes: [Quote("@\"", "\""), .double, .single], traits: [.cStrings, .hashWords, .atWords]),
        Language(.ruby, keywords: "alias and attr_accessor attr_reader attr_writer begin BEGIN break case class def do else elsif end END ensure extend false for if in include module next nil not or prepend private protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield",
                 comments: ["#"], block: nil, quotes: [Quote("\"", spans: true, hole: "#{"), Quote("'", spans: true), Quote("`", hole: "#{")], traits: [.regex, .labels, .symbols, .heredocs]),
        Language(.php, keywords: "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum exit extends false final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new null or parent print private protected public readonly require require_once return self static switch throw trait true try unset use var while xor yield",
                 types: "bool float int iterable mixed never object string void", comments: ["//", "#"], quotes: [Quote("\"", spans: true, hole: "{$"), Quote("'", spans: true)], traits: [.dollarVariables, .labels, .ignoresCase, .heredocs]),
        Language(.shell, keywords: "alias break case continue declare do done elif else esac eval exec exit export false fi for function if in local readonly return select set shift source then trap true typeset unset until while", comments: ["#"], block: nil,
                 quotes: [Quote("$'", "'", spans: true), Quote("\"", spans: true, hole: "$("), Quote("'", spans: true, escapes: false), Quote("`")], capitals: false, traits: [.dollarVariables, .shellWords, .heredocs]),
        Language(.sql, keywords: "add all alter analyze and any array as asc begin between by cascade case cast check collate column comment commit concurrently conflict constraint create cross current_date current_time current_timestamp cursor database declare default deferrable deferred delete desc distinct do drop each else elsif end escape except exception execute exists explain extension false fetch filter following for foreign from full function generated grant group having if ilike immutable in index inherits initially inner insert instead intersect interval into is join key lateral left like limit lock loop materialized natural new not nothing null nulls offset old on only or order outer over partition perform policy preceding primary procedure raise recursive references refresh rename replace restrict return returning returns revoke right rollback row rows schema select sequence set similar some stable strict table temp temporary then to transaction trigger true truncate unbounded union unique unlogged update using vacuum values view volatile when where while window with without",
                 soft: "enum language role security start type user", types: "bigint bigserial bit blob bool boolean bytea char character cidr citext date datetime datetime2 decimal double float float8 inet int int2 int4 int8 integer json jsonb money nchar numeric nvarchar precision real serial smallint text time timestamp timestamptz timetz tinyint tsvector uuid varbinary varchar varying vector xml",
                 comments: ["--"], quotes: [Quote("'", spans: true, escapes: false, doubles: true), Quote("\"", escapes: false, doubles: true), Quote("`", escapes: false)], capitals: false, traits: [.ignoresCase]),
        Language(.css, .styles, comments: [], capitals: false),
        Language(.scss, .styles, capitals: false),
        Language(.html, .markup, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.xml, .markup, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.vue, .markup, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.svelte, .markup, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.liquid, .markup, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.liquidCode, keywords: "and as assign blank block break capture case comment contains continue cycle decrement doc echo else elsif empty endblock endcapture endcase endcomment enddoc endfor endform endif endjavascript endpaginate endraw endschema endstyle endstylesheet endtablerow endunless false for form if in include increment javascript layout liquid nil not or paginate raw render schema section sections style stylesheet tablerow true unless when with",
                 comments: [], block: nil, quotes: [Quote("\"", escapes: false), Quote("'", escapes: false)], capitals: false, traits: [.labels]),
        Language(.yaml, .yaml, keywords: "true false null yes no on off True False Null Yes No On Off TRUE FALSE NULL YES NO ON OFF", comments: ["#"], block: nil, capitals: false, traits: [.shellWords]),
        Language(.toml, .toml, keywords: "true false null yes no on off inf nan", comments: ["#", ";"], block: nil, quotes: [Quote("\"\"\"", spans: true), Quote("'''", spans: true, escapes: false), .double, Quote("'", escapes: false)], capitals: false, traits: [.shellWords]),
        Language(.markdown, .markdown, comments: [], block: ("<!--", "-->"), quotes: [], capitals: false),
        Language(.dockerfile, .docker, keywords: "add arg cmd copy entrypoint env expose from healthcheck label maintainer onbuild run shell stopsignal user volume workdir", comments: ["#"], block: nil, capitals: false, traits: [.shellWords, .ignoresCase]),
        Language(.makefile, .make, keywords: "define else endef endif export ifdef ifeq ifndef ifneq include override private sinclude undefine unexport vpath", comments: ["#"], block: nil, quotes: [], capitals: false, traits: [.shellWords]),
        Language(.dart, keywords: "abstract as assert async await base bool break case catch class const continue covariant default deferred do double dynamic else enum export extends extension external factory false final finally for if implements import in int interface is late library mixin new null num on operator part required rethrow return sealed static super switch this throw true try typedef var void when while with yield",
                 soft: "get hide of set show sync", quotes: [Quote("\"\"\"", spans: true, hole: "${"), Quote("'''", spans: true, hole: "${"), Quote("\"", hole: "${"), Quote("'", hole: "${")], traits: [.labels, .atWords]),
        Language(.graphql, keywords: "directive enum extend false fragment implements input interface mutation null on query scalar schema subscription true type union", comments: ["#"], block: nil, quotes: [Quote("\"\"\"", spans: true), .double], traits: [.labels, .atWords]),
        Language(.proto, keywords: "datasource enum extend extensions false generator import map max message model oneof option optional package public repeated required reserved returns rpc service stream syntax to true type view", types: "bool bytes double fixed32 fixed64 float int32 int64 sfixed32 sfixed64 sint32 sint64 string uint32 uint64", traits: [.atWords]),
        Language(.hcl, keywords: "data else endfor endif false for if in locals module moved null output provider resource terraform true variable", types: "any bool list map number object set string tuple", comments: ["#", "//"], quotes: [Quote("\"", hole: "${")], capitals: false, traits: [.heredocs, .labels]),
        Language(.lua, keywords: "and break do else elseif end false for function goto if in local nil not or repeat return self then true until while", comments: ["--"], block: ("--[[", "]]"), quotes: [Quote("[[", "]]", spans: true, escapes: false), .double, .single], capitals: false),
    ]
}
