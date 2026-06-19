import Foundation

/// Builds and serves a per-space knowledge graph using the `graphify` tool.
///
/// - Build: `graphify update <project>` (code-only, no LLM) for each project,
///   then `graphify merge-graphs …` into one space `graph.json`.
/// - Serve: graphify's MCP stdio server (`<graphify-python> -m graphify.serve
///   <graph.json>`), injected into sessions via `claude --mcp-config`.
public enum KnowledgeGraphService {

    // MARK: - Paths

    public static func supportDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm/spaces", isDirectory: true)
    }

    public static func spaceDirectory(spaceID: UUID) -> URL {
        supportDirectory().appendingPathComponent(spaceID.uuidString, isDirectory: true)
    }

    public static func graphPath(spaceID: UUID) -> URL {
        spaceDirectory(spaceID: spaceID).appendingPathComponent("graph.json")
    }

    public static func mcpConfigPath(spaceID: UUID) -> URL {
        spaceDirectory(spaceID: spaceID).appendingPathComponent("mcp.json")
    }

    /// Cached rendered visualization HTML (avoids re-parsing a huge graph.json).
    public static func vizHTMLPath(spaceID: UUID) -> URL {
        spaceDirectory(spaceID: spaceID).appendingPathComponent("viz.html")
    }

    private static func vendorDirectory() -> URL {
        supportDirectory().deletingLastPathComponent().appendingPathComponent("vendor", isDirectory: true)
    }

    /// Returns the vis-network library source, downloading a pinned version once
    /// to app support (then cached). Inlined into the viz HTML so there's no
    /// per-load CDN dependency. Blocking; call off-main.
    public static func ensureVisNetworkLibrary() -> String? {
        let url = vendorDirectory().appendingPathComponent("vis-network.min.js")
        if let data = try? Data(contentsOf: url), !data.isEmpty,
           let source = String(data: data, encoding: .utf8) { return source }

        try? FileManager.default.createDirectory(at: vendorDirectory(), withIntermediateDirectories: true)
        let pinned = "https://unpkg.com/vis-network@9.1.9/standalone/umd/vis-network.min.js"
        let curl = ["/usr/bin/curl", "/opt/homebrew/bin/curl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/curl"
        _ = ProcessRunner.run(executable: curl, arguments: ["-fsSL", pinned, "-o", url.path])
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let source = String(data: data, encoding: .utf8) else { return nil }
        return source
    }

    // MARK: - Resolution

    /// Resolves the Python interpreter graphify runs under, by reading the
    /// `#!` shebang of the `graphify` launcher script.
    public static func resolvePython(graphifyPath: String) -> String? {
        guard let data = FileManager.default.contents(atPath: graphifyPath),
              let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n", maxSplits: 1) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#!") else { return nil }
            let path = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return path.isEmpty ? nil : path
        }
        return nil
    }

    // MARK: - MCP config

    /// The `--mcp-config` JSON wiring graphify's MCP server for a graph file.
    public static func mcpConfigJSON(python: String, graphPath: String) -> String {
        let object: [String: Any] = [
            "mcpServers": [
                "space-kg": [
                    "command": python,
                    "args": ["-m", "graphify.serve", graphPath],
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    // MARK: - Counts

    /// Reads node/edge counts from a graphify `graph.json`.
    public static func readGraphCounts(graphPath: URL) -> (nodes: Int, edges: Int)? {
        guard let data = try? Data(contentsOf: graphPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let nodes = (obj["nodes"] as? [Any])?.count ?? 0
        let edges = (obj["edges"] as? [Any])?.count ?? (obj["links"] as? [Any])?.count ?? 0
        return (nodes, edges)
    }

    // MARK: - Visualization

    /// Renders a graphify `graph.json` into a self-contained interactive
    /// vis-network HTML page (force-directed, scroll-to-zoom, pan, drag).
    ///
    /// For large graphs only the `nodeLimit` highest-degree nodes (and edges
    /// among them) are rendered — a full graph can be hundreds of MB, which no
    /// browser graph can draw. `libraryJS` is the vis-network source, inlined
    /// directly (no CDN). Returns nil if the graph can't be read.
    public static func visualizationHTML(graphPath: URL, libraryJS: String, nodeLimit: Int = 400) -> String? {
        guard let data = try? Data(contentsOf: graphPath),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rawNodes = (obj["nodes"] as? [[String: Any]]) ?? []
        let rawEdges = (obj["links"] as? [[String: Any]]) ?? (obj["edges"] as? [[String: Any]]) ?? []
        let directed = (obj["directed"] as? Bool) ?? false
        let totalNodes = rawNodes.count

        // Degree (incident edge count) per node id, to pick the most-connected.
        var degree: [String: Int] = [:]
        degree.reserveCapacity(totalNodes)
        for edge in rawEdges {
            if let s = edge["source"] { degree["\(s)", default: 0] += 1 }
            if let t = edge["target"] { degree["\(t)", default: 0] += 1 }
        }

        // Select the nodes to render.
        let selectedNodes: [[String: Any]]
        if totalNodes > nodeLimit {
            selectedNodes = Array(
                rawNodes.sorted { (degree["\($0["id"] ?? "")"] ?? 0) > (degree["\($1["id"] ?? "")"] ?? 0) }
                    .prefix(nodeLimit)
            )
        } else {
            selectedNodes = rawNodes
        }
        let keep = Set(selectedNodes.compactMap { $0["id"].map { "\($0)" } })

        var visNodes: [[String: Any]] = []
        for node in selectedNodes {
            guard let id = node["id"] else { continue }
            var entry: [String: Any] = ["id": id, "label": (node["label"] as? String) ?? "\(id)"]
            if let community = node["community"] { entry["group"] = community }
            var tip = (node["file_type"] as? String) ?? ""
            if let loc = node["source_location"] as? String { tip += tip.isEmpty ? loc : " · \(loc)" }
            if !tip.isEmpty { entry["title"] = tip }
            visNodes.append(entry)
        }
        var visEdges: [[String: Any]] = []
        for edge in rawEdges {
            guard let from = edge["source"], let to = edge["target"],
                  keep.contains("\(from)"), keep.contains("\(to)") else { continue }
            var entry: [String: Any] = ["from": from, "to": to]
            if let relation = edge["relation"] as? String { entry["title"] = relation; entry["label"] = relation }
            visEdges.append(entry)
        }

        guard let nodesData = try? JSONSerialization.data(withJSONObject: visNodes),
              let edgesData = try? JSONSerialization.data(withJSONObject: visEdges),
              let nodesJSON = String(data: nodesData, encoding: .utf8),
              let edgesJSON = String(data: edgesData, encoding: .utf8) else { return nil }

        let truncated = totalNodes > visNodes.count
        let banner = truncated
            ? "showing top \(visNodes.count) of \(totalNodes) nodes (most connected)"
            : "\(visNodes.count) nodes"
        let arrows = directed ? "to" : ""
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <script>\(libraryJS)</script>
        <style>
          html,body,#net{margin:0;padding:0;height:100%;width:100%;background:#1c1c1e;overflow:hidden;}
          #hint{position:fixed;bottom:8px;left:10px;color:#777;font:11px -apple-system,sans-serif;}
        </style></head><body>
        <div id="net"></div><div id="hint">\(banner) · scroll to zoom · drag to pan</div>
        <script>
          const nodes=new vis.DataSet(\(nodesJSON));
          const edges=new vis.DataSet(\(edgesJSON));
          const options={
            nodes:{shape:'dot',size:14,font:{color:'#e0e0e0',size:13,face:'-apple-system'},borderWidth:1},
            edges:{arrows:'\(arrows)',color:{color:'#555',highlight:'#36c',hover:'#888'},
                   smooth:{type:'continuous'},font:{size:9,color:'#888',strokeWidth:0},
                   labelHighlightBold:false,hidden:false},
            physics:{barnesHut:{gravitationalConstant:-9000,springLength:130,springConstant:0.03},
                     stabilization:{iterations:250},minVelocity:0.5},
            interaction:{hover:true,zoomView:true,dragView:true,dragNodes:true,
                         navigationButtons:true,keyboard:true,tooltipDelay:120,multiselect:true},
            layout:{improvedLayout:true}
          };
          const net=new vis.Network(document.getElementById('net'),{nodes,edges},options);
          // Show edge labels only on hover/zoom to reduce clutter.
          net.on('zoom',function(p){ edges.update(edges.get().map(e=>({id:e.id,font:{size:p.scale>1.3?9:0}}))); });
        </script></body></html>
        """
    }

    // MARK: - Build

    /// Builds the merged space graph from its projects. Blocking; run off-main.
    /// `log` receives progress lines as they happen.
    public static func build(
        graphifyPath: String,
        environment: [String: String],
        spaceID: UUID,
        projectPaths: [String],
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) -> KGBuildResult {
        let existing = projectPaths.filter { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
        guard !existing.isEmpty else {
            log("⚠ No project folders to scan.")
            return KGBuildResult(success: false, status: KGStatus(), message: "No existing project directories to index.")
        }
        log("Scanning \(existing.count) project folder(s) added to this space:")
        for path in existing { log("  • \(path)") }

        // 1. Build a code-only graph per project (no LLM).
        var projectGraphs: [String] = []
        for path in existing {
            let name = URL(fileURLWithPath: path).lastPathComponent
            log("")
            log("▶ Indexing \(name)  (\(path))")
            let code = ProcessRunner.runStreaming(executable: graphifyPath, arguments: ["update", path],
                                                  currentDirectory: path, environment: environment) { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { log("   \(trimmed)") }
            }
            let graph = URL(fileURLWithPath: path).appendingPathComponent("graphify-out/graph.json")
            if FileManager.default.fileExists(atPath: graph.path) {
                projectGraphs.append(graph.path)
                log("   ✓ \(name) graph ready")
            } else {
                log("   ⚠ \(name): no graph produced (exit \(code))")
            }
        }
        guard !projectGraphs.isEmpty else {
            log("⚠ graphify produced no graph for any project.")
            return KGBuildResult(success: false, status: KGStatus(projectCount: existing.count),
                                 message: "graphify produced no graph for any project.")
        }

        // 2. Merge (or copy single) into the space graph.
        let spaceDir = spaceDirectory(spaceID: spaceID)
        try? FileManager.default.createDirectory(at: spaceDir, withIntermediateDirectories: true)
        let outGraph = graphPath(spaceID: spaceID)
        try? FileManager.default.removeItem(at: outGraph)

        log("")
        if projectGraphs.count == 1 {
            log("Using single project graph for the space.")
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: projectGraphs[0]), to: outGraph)
        } else {
            log("Merging \(projectGraphs.count) project graphs into the space graph…")
            var args = ["merge-graphs"]
            args.append(contentsOf: projectGraphs)
            args.append(contentsOf: ["--out", outGraph.path])
            _ = ProcessRunner.runStreaming(executable: graphifyPath, arguments: args,
                                           currentDirectory: spaceDir.path, environment: environment) { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { log("   \(trimmed)") }
            }
        }
        guard FileManager.default.fileExists(atPath: outGraph.path) else {
            log("⚠ Failed to assemble the space graph.")
            return KGBuildResult(success: false, status: KGStatus(projectCount: existing.count),
                                 message: "Failed to assemble the space graph.")
        }

        // 3. Write the MCP config pointing at the space graph.
        if let python = resolvePython(graphifyPath: graphifyPath) {
            let json = mcpConfigJSON(python: python, graphPath: outGraph.path)
            try? json.write(to: mcpConfigPath(spaceID: spaceID), atomically: true, encoding: .utf8)
            log("Wrote MCP config (space-kg) → \(mcpConfigPath(spaceID: spaceID).path)")
        }

        let counts = readGraphCounts(graphPath: outGraph) ?? (0, 0)
        log("")
        log("✓ Done — space graph: \(counts.nodes) nodes, \(counts.edges) edges from \(existing.count) project(s).")
        let status = KGStatus(nodes: counts.nodes, edges: counts.edges,
                              projectCount: existing.count, builtAt: Date())
        return KGBuildResult(success: true, status: status,
                             message: "Indexed \(existing.count) project(s): \(counts.nodes) nodes, \(counts.edges) edges.")
    }

    /// Ensures the `mcp` Python package is available in graphify's env (needed
    /// for the MCP server). Best-effort; returns whether `import mcp` succeeds.
    @discardableResult
    public static func ensureMCPInstalled(python: String, environment: [String: String]) -> Bool {
        func importsOK() -> Bool {
            ProcessRunner.run(executable: python, arguments: ["-c", "import mcp"], environment: environment).succeeded
        }
        if importsOK() { return true }
        let shell = environment["SHELL"] ?? "/bin/zsh"
        _ = ProcessRunner.run(executable: shell, arguments: ["-lic", "uv pip install --python '\(python)' mcp"],
                              environment: environment)
        return importsOK()
    }

    /// The MCP config path for a built space graph, or nil if not built.
    public static func mcpConfigPathIfBuilt(spaceID: UUID) -> String? {
        let config = mcpConfigPath(spaceID: spaceID)
        let graph = graphPath(spaceID: spaceID)
        guard FileManager.default.fileExists(atPath: config.path),
              FileManager.default.fileExists(atPath: graph.path) else { return nil }
        return config.path
    }
}
