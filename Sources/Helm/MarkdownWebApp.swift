import Foundation

/// A self-contained HTML page that renders GitHub-flavored markdown offline using
/// vendored `marked.js` + `highlight.js`. Call `render(md)` from Swift via `evaluateJavaScript`.
enum MarkdownWebApp {
    static func makeHTML() -> String {
        shell
            .replacingOccurrences(of: "/*__HLJS_CSS__*/", with: asset("github-dark.min", "css"))
            .replacingOccurrences(of: "/*__MARKED_JS__*/", with: asset("marked.min", "js"))
            .replacingOccurrences(of: "/*__HLJS_JS__*/", with: asset("highlight.min", "js"))
    }

    private static func asset(_ name: String, _ ext: String) -> String {
        guard let bundle = resourceBundle else { return "" }
        let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Resources")
            ?? bundle.url(forResource: name, withExtension: ext)
        guard let url, let s = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return s
    }

    /// The `Helm` target's SwiftPM resource bundle, resolved WITHOUT `Bundle.module`.
    ///
    /// `Bundle.module`'s compiler-synthesized accessor calls `fatalError("unable to find
    /// bundle …")` when the `.bundle` isn't next to the executable — an uncatchable trap that
    /// hard-crashes the whole app the first time the markdown view renders (e.g. a Helm.app
    /// packaged without `Helm_Helm.bundle`). Resolving it by hand instead lets a missing
    /// bundle degrade to plain-text markdown (see the `render()` fallback below) rather than
    /// killing the process. Resolved once, lazily.
    private static let resourceBundle: Bundle? = {
        let bundleName = "Helm_Helm.bundle"
        let candidates: [URL?] = [
            Bundle.main.resourceURL,                     // <App>.app/Contents/Resources
            Bundle.main.bundleURL,                       // <App>.app
            Bundle(for: BundleToken.self).resourceURL,   // dev / SwiftPM layouts
            Bundle(for: BundleToken.self).bundleURL,
        ]
        for base in candidates.compactMap({ $0 }) {
            if let bundle = Bundle(url: base.appendingPathComponent(bundleName)) { return bundle }
        }
        return Bundle(for: BundleToken.self)             // last resort; url(forResource:) may return nil
    }()

    private final class BundleToken {}

    private static let shell = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
    /*__HLJS_CSS__*/
    :root{ --text:#ebebeb; --muted:#8c8c99; --accent:#7866F5; --stroke:#ffffff14; --code:#1b1922; }
    html,body{margin:0;background:transparent;color:var(--text);
      font:14px/1.65 -apple-system,system-ui,Segoe UI,sans-serif;-webkit-text-size-adjust:100%}
    .markdown-body{padding:22px 26px;max-width:920px}
    h1,h2,h3,h4{line-height:1.25;font-weight:650;margin:1.2em 0 .5em}
    h1{font-size:1.7em;border-bottom:1px solid var(--stroke);padding-bottom:.25em}
    h2{font-size:1.35em;border-bottom:1px solid var(--stroke);padding-bottom:.2em}
    h3{font-size:1.13em} h4{font-size:1em;color:var(--muted)}
    p{margin:.6em 0} a{color:var(--accent);text-decoration:none} a:hover{text-decoration:underline}
    code{background:var(--code);padding:.15em .35em;border-radius:5px;font-size:.88em;
      font-family:ui-monospace,SFMono-Regular,Menlo,monospace}
    pre{background:var(--code);padding:12px 14px;border-radius:10px;overflow:auto;border:1px solid var(--stroke)}
    pre code{background:none;padding:0}
    table{border-collapse:collapse;margin:1em 0;display:block;overflow:auto;width:max-content;max-width:100%}
    th,td{border:1px solid var(--stroke);padding:6px 10px;text-align:left} th{background:#ffffff0a}
    blockquote{margin:1em 0;padding:.2em 1em;border-left:3px solid var(--accent);color:var(--muted)}
    ul,ol{padding-left:1.4em} li{margin:.2em 0} li input[type=checkbox]{margin-right:.45em}
    img{max-width:100%} hr{border:none;border-top:1px solid var(--stroke);margin:1.5em 0}
    </style></head>
    <body><article id="content" class="markdown-body"></article>
    <script>/*__MARKED_JS__*/</script>
    <script>/*__HLJS_JS__*/</script>
    <script>
      function render(md){
        var el = document.getElementById('content');
        try{
          el.innerHTML = window.marked ? window.marked.parse(md, {gfm:true, breaks:false}) : md;
          if(window.hljs){ el.querySelectorAll('pre code').forEach(function(b){ try{ window.hljs.highlightElement(b); }catch(e){} }); }
          window.scrollTo(0,0);
        }catch(e){ el.textContent = String(e); }
      }
    </script></body></html>
    """
}
