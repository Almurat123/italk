import Foundation

/// Candidate recognition is a size-only pass. Registration always hashes every
/// pinned file; neither a repository name nor config.json is proof of identity.
public enum LocalModelDiscovery {
    public struct Match:Identifiable,Sendable {
        public let artifact:ModelArtifact
        public let folder:URL
        public var id:String{artifact.id+"|"+folder.path}
    }
    public static func candidates(at folder:URL,artifacts:[ModelArtifact])->[Match] {
        artifacts.filter{a in
            !a.files.isEmpty && a.files.allSatisfy{f in
                f.bytes>0 && f.sha256.count==64 && ModelStore.fileSize(folder.appendingPathComponent(f.name).resolvingSymlinksInPath())==f.bytes
            }
        }.map{Match(artifact:$0,folder:folder)}
    }
    public static func verify(_ artifact:ModelArtifact,at folder:URL)throws {
        guard !artifact.files.isEmpty else{throw ModelStoreError.importUnsupported}
        for f in artifact.files {
            try Task.checkCancellation()
            let path=folder.appendingPathComponent(f.name).resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath:path.path) else{throw ModelStoreError.importMissing(file:f.name)}
            guard ModelStore.fileSize(path)==f.bytes else{throw ModelStoreError.sizeMismatch(file:f.name)}
            guard try ModelStore.sha256(of:path)==f.sha256 else{throw ModelStoreError.integrityFailure(file:f.name)}
        }
    }
    /// The engine receives the whole linked directory. Refuse extra files
    /// that could alter weight/config loading outside the pinned manifest.
    public static func verifyAssociation(_ artifact:ModelArtifact,at folder:URL)throws {
        let allowed=Set(artifact.files.map(\.name))
        let docs:Set<String>=["README.md","LICENSE","LICENSE.txt","LICENSE.md",".gitattributes",".gitignore"]
        guard let entries=FileManager.default.enumerator(atPath:folder.path) else{throw ModelStoreError.importUnsupported}
        for case let relative as String in entries {
            let url=folder.appendingPathComponent(relative)
            if allowed.contains(relative) || docs.contains(relative){continue}
            if (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true && allowed.contains(where:{$0.hasPrefix(relative+"/")}){continue}
            throw ModelStoreError.importUnsupported
        }
        try verify(artifact,at:folder)
    }
    /// Scan only an explicitly chosen folder, never the whole disk. Hugging
    /// Face snapshots are supported (files may link into its blob cache).
    public static func scan(_ selection:URL,artifacts:[ModelArtifact],limit:Int=1000)->[Match] {
        let fm=FileManager.default
        var directory:ObjCBool=false
        guard fm.fileExists(atPath:selection.path,isDirectory:&directory) else{return []}
        let root=directory.boolValue ? selection:selection.deletingLastPathComponent()
        var results=candidates(at:root,artifacts:artifacts)
        if !directory.boolValue || !results.isEmpty{return results}
        guard let walk=fm.enumerator(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{return []}
        var visited=0
        for case let url as URL in walk {
            if Task.isCancelled || visited>=limit{break};visited+=1
            guard let v=try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),v.isDirectory==true,v.isSymbolicLink != true else{continue}
            if walk.level>5{walk.skipDescendants();continue}
            if ["blobs","refs",".git","partial"].contains(url.lastPathComponent){walk.skipDescendants();continue}
            let matches=candidates(at:url,artifacts:artifacts)
            if !matches.isEmpty{results+=matches;walk.skipDescendants()}
        }
        return results
    }
}
