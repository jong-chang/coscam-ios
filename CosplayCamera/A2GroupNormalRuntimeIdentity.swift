import Foundation
import Darwin
import MachO

// Passive normal-route metadata only. No unlit policy, operation, consumption
// namespace, radio grant or capture authority is used.
enum A2GroupNormalRuntimeIdentity {
    static func actualContainingCodeUUID()->String? {
        let header=UnsafeRawPointer(#dsohandle).assumingMemoryBound(to:mach_header.self)
        let is64=header.pointee.magic==MH_MAGIC_64
        guard is64 || header.pointee.magic==MH_MAGIC,header.pointee.ncmds<=4096,header.pointee.sizeofcmds<=1_048_576 else{return nil}
        let start=is64 ? MemoryLayout<mach_header_64>.size:MemoryLayout<mach_header>.size
        let raw=UnsafeRawPointer(header),end=start+Int(header.pointee.sizeofcmds)
        var offset=start,identity:String?
        for _ in 0..<header.pointee.ncmds {
            guard offset+MemoryLayout<load_command>.size<=end else{return nil}
            let command=raw.advanced(by:offset).load(as:load_command.self),size=Int(command.cmdsize)
            guard size>=MemoryLayout<load_command>.size,offset+size<=end else{return nil}
            if command.cmd==LC_UUID,size>=MemoryLayout<uuid_command>.size {
                identity=UUID(uuid:raw.advanced(by:offset).load(as:uuid_command.self).uuid).uuidString;break
            }
            offset+=size
        }
        guard let identity,identity != "00000000-0000-0000-0000-000000000000" else{return nil}
        return identity
    }
    static func snapshot()->[String:Any] {
        ["schema":"coscam-N-normal-runtime-identity-v1","route":"CameraView.normalWhiteShutter",
         "pid":getpid(),"codeImageLCUUID":actualContainingCodeUUID() as Any? ?? NSNull(),
         "codeImageLCUUIDSource":"#dsohandle","protocolCandidate":A2GroupNormalCandidateIdentity.value,
         "bundleIdentifier":Bundle.main.bundleIdentifier as Any? ?? NSNull(),
         "bundleVersion":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as Any? ?? NSNull(),
         "shortVersion":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as Any? ?? NSNull(),
         "executionProfile":Bundle.main.object(forInfoDictionaryKey:"CosCAMExecutionProfile") as Any? ?? NSNull(),
         "nonFiringQualificationOnly":Bundle.main.object(forInfoDictionaryKey:"CosCAMNonFiringQualificationOnly") as Any? ?? NSNull(),
         "argumentsAreAuthority":false]
    }
    static func recordStartup() {
        let value=snapshot()
        guard let uuid=value["codeImageLCUUID"] as? String,
              let bytes=try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]) else{return}
        let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("A2GroupNormalRuntime-v1",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try bytes.write(to:folder.appendingPathComponent(String(getpid())+"-"+uuid+".json"),options:.withoutOverwriting)
        }catch {} // Metadata failure grants nothing; per-entry metadata stays actual.
    }
}
