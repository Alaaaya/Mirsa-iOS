import Foundation

struct LocalFileServer43Response {
    var status: Int
    var type = "text/plain; charset=utf-8"
    var data = Data()
    var file: FileHandle?
    var size: Int64? = nil
    var importIPA = false
    var headers: [String: String] = [:]
    init(_ status: Int, _ text: String = "", type: String = "text/plain; charset=utf-8") {
        self.status = status; self.type = type; self.data = Data(text.utf8)
    }
}

extension LocalFileServer43Session {
    func respond(_ request: LocalFileServer43Request, body: URL) -> LocalFileServer43Response {
        do {
            let path = try authorize(request)
            let parts = try LocalFileServer43Storage.components(path)
            switch request.method {
            case "OPTIONS":
                var response = LocalFileServer43Response(204)
                response.headers = ["DAV": "1", "Allow": "OPTIONS, GET, HEAD, POST, PUT, PROPFIND, MKCOL, MOVE, COPY, DELETE"]
                return response
            case "GET", "HEAD":
                let info = try storage.entry(parts)
                if info.directory {
                    return LocalFileServer43Response(200, try page(parts), type: "text/html; charset=utf-8")
                }
                let file = try storage.read(parts)
                let size = try file.seekToEnd()
                try file.seek(toOffset: 0)
                var response = LocalFileServer43Response(200)
                response.type = "application/octet-stream"; response.file = file; response.size = Int64(size)
                response.headers["Content-Disposition"] = "attachment"
                return response
            case "PROPFIND":
                let depth = request.headers["depth"] ?? "infinity"
                guard depth == "0" || depth == "1" else { throw LocalFileServer43Failure(403) }
                let info = try storage.entry(parts)
                var entries: [([String], LocalFileServer43Storage.Entry)] = [(parts, info)]
                if depth == "1" && info.directory {
                    entries += try storage.list(parts).map { (parts + [$0.name], $0) }
                }
                let xml = entries.map { path, entry in
                    let resource = entry.directory ? "<d:collection/>" : ""
                    let link = href(path) + (entry.directory && !path.isEmpty ? "/" : "")
                    return "<d:response><d:href>\(Self.escape(link))</d:href><d:propstat><d:prop><d:displayname>\(Self.escape(entry.name))</d:displayname><d:resourcetype>\(resource)</d:resourcetype><d:getcontentlength>\(entry.size)</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
                }.joined()
                var response = LocalFileServer43Response(207, "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:multistatus xmlns:d=\"DAV:\">" + xml + "</d:multistatus>", type: "application/xml; charset=utf-8")
                response.headers["DAV"] = "1"
                return response
            case "POST":
                guard path == "/upload", request.length > 0 else { throw LocalFileServer43Failure(405) }
                var response = LocalFileServer43Response(200, "Continue on your iPhone.")
                response.importIPA = true
                return response
            case "PUT":
                try storage.put(parts, source: body)
                return LocalFileServer43Response(201)
            case "MKCOL":
                guard request.length == 0 else { throw LocalFileServer43Failure(415) }
                try storage.mkdir(parts)
                return LocalFileServer43Response(201)
            case "DELETE":
                try storage.remove(parts)
                return LocalFileServer43Response(204)
            case "MOVE", "COPY":
                guard let raw = request.headers["destination"] else { throw LocalFileServer43Failure(400) }
                // Always fail rather than overwrite existing items, even when a client requests overwrite.
                let to = try destination(raw)
                try storage.transfer(parts, to: to, move: request.method == "MOVE")
                return LocalFileServer43Response(201)
            default: return LocalFileServer43Response(405)
            }
        } catch let error as LocalFileServer43Failure {
            return LocalFileServer43Response(error.status, "Request could not be completed (\(error.status)).")
        } catch {
            return LocalFileServer43Response(500, "File operation failed.")
        }
    }

    private func page(_ parts: [String]) throws -> String {
        let entries = try storage.list(parts)
        let rows = entries.map { entry in
            let link = Self.escape(href(parts + [entry.name]))
            let name = Self.escape(entry.name)
            return """
            <article><a href="\(link)\(entry.directory ? "/" : "")">\(entry.directory ? "▣" : "↗") &nbsp; \(name)</a><small>\(entry.directory ? "Folder" : String(entry.size) + " bytes")</small><button data-move="\(link)">Rename</button><button data-delete="\(link)">Delete</button></article>
            """
        }.joined()
        let parent = Self.escape(href(Array(parts.dropLast()))) + "/"
        let current = Self.escape(href(parts)) + (parts.isEmpty ? "" : "/")
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Mirsa Files</title><style>
        :root{color-scheme:dark;background:#121019;color:#f5f0ff;font-family:Georgia,serif}
        body{max-width:980px;margin:6vh auto;padding:24px}header{border-bottom:1px solid #645478;padding-bottom:30px}
        h1{font-size:clamp(36px,7vw,72px);font-weight:normal;margin:8px 0}p,small{color:#c3b5d2}
        nav{display:flex;gap:12px;flex-wrap:wrap;margin:24px 0}button,.button{background:#c6a3ff;color:#20132d;border:0;border-radius:8px;padding:12px 18px;cursor:pointer;font:16px Georgia}
        a{color:inherit;text-decoration:none;overflow-wrap:anywhere}a:hover{text-decoration:underline}
        article{display:flex;align-items:center;gap:14px;border-bottom:1px solid #382e43;padding:18px 0}
        article a{flex:1}article button{padding:8px;background:#2e253c;color:#eee}
        #status{min-height:24px}footer{margin-top:40px;border-top:1px solid #382e43;padding-top:20px}
        @media(max-width:620px){article{flex-wrap:wrap}article a{flex-basis:70%}small{flex-basis:100%}}
        </style></head><body><header><p>MIRSA / LOCAL SESSION</p><h1>Your files.<br>Within reach.</h1>
        <p>Only the folder selected on your iPhone is shared. Keep Mirsa open.</p></header>
        <nav><a class="button" href="\(parent)">Parent folder</a><button id="folder">New folder</button><button id="upload">Upload files</button><button id="install">Install IPA</button></nav>
        <div id="drop" role="button" tabindex="0" class="button">Drop an IPA here to install, or click to choose</div><input type="file" id="files" multiple hidden><input type="file" id="ipa" accept=".ipa" hidden><p id="status" role="status"></p>
        <main data-current="\(current)">\(rows)</main><footer>Private session. Anyone with this link on your Wi-Fi can access these files. Stop sharing on your iPhone to revoke it.</footer>
        <script>
        const main=document.querySelector('main'),status=document.getElementById('status');
        const base=main.dataset.current.replace(/\\/$/,'')+'/';
        const session=location.pathname.split('/').slice(0,3).join('/');
        function segment(name){if(!name||name==='.'||name==='..'||/[\\/\\\\%]/.test(name))throw Error('Use a simple file name');return encodeURIComponent(name)}
        async function send(url,method,body,headers={}){status.textContent='Transferring…';const r=await fetch(url,{method,body,headers,credentials:'omit',redirect:'error'});if(!r.ok)throw Error('Request failed ('+r.status+')');return r}
        function fail(e){status.textContent=e.message}
        document.getElementById('folder').onclick=async()=>{try{const n=prompt('Folder name');if(n===null)return;await send(base+segment(n),'MKCOL');location.reload()}catch(e){fail(e)}};
        document.getElementById('upload').onclick=()=>document.getElementById('files').click();
        document.getElementById('files').onchange=async e=>{try{for(const f of e.target.files)await send(base+segment(f.name),'PUT',f);location.reload()}catch(e){fail(e)}};
        document.getElementById('install').onclick=()=>document.getElementById('ipa').click();
        const drop=document.getElementById('drop');drop.onclick=()=>document.getElementById('ipa').click();
        drop.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();drop.click()}};
        drop.ondragover=e=>e.preventDefault();drop.ondrop=e=>{e.preventDefault();install(e.dataTransfer.files[0])};
        function install(f){if(!f)return;if(!f.name.toLowerCase().endsWith('.ipa')){fail(Error('Choose an IPA file'));return}
        const x=new XMLHttpRequest();x.open('POST',session+'/upload');x.upload.onprogress=e=>{status.textContent=e.lengthComputable?'Uploading '+Math.floor(e.loaded/e.total*100)+'%':'Uploading…'};
        x.onload=()=>{status.textContent=x.status===200?'Sent. Continue on your iPhone.':'Transfer failed ('+x.status+')'};
        x.onerror=()=>fail(Error('Connection lost'));x.send(f)}
        document.getElementById('ipa').onchange=e=>install(e.target.files[0]);
        document.querySelectorAll('[data-delete]').forEach(b=>b.onclick=async()=>{if(!confirm('Delete this item? Folders must be empty.'))return;try{await send(b.dataset.delete,'DELETE');location.reload()}catch(e){fail(e)}});
        document.querySelectorAll('[data-move]').forEach(b=>b.onclick=async()=>{try{const n=prompt('New name');if(n===null)return;await send(b.dataset.move,'MOVE',null,{'Destination':base+segment(n),'Overwrite':'F'});location.reload()}catch(e){fail(e)}});
        </script></body></html>
        """
    }
}
