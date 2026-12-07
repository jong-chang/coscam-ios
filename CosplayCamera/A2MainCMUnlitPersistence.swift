#if COSCAM_A2_MAIN_CM_UNLIT_DRIVER
import Foundation
import CryptoKit
import Darwin
import MachO

// Exclusive/synchronize/bounded-read primitives adapted from frozen v21.
// No radio grants, probe profile, lease or diagnostic wait is reused.
enum A2MainCMUnlitHash {
    static func of(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
}
struct A2MainCMUnlitSyncMechanism:Encodable,Sendable {
    let fileSync:String,directorySync:String,fallbackErrno:Int32?
    let assurance="process-crash reservation only; no power-loss guarantee"
}
enum A2MainCMUnlitIO {
    struct Failure:Error,Encodable,Sendable {
        let stage:String,code:Int32,filePresent:Bool,closeError:Int32?
        var diagnostic:String {"storage."+stage+"."+String(code)}
    }
    struct Receipt:Sendable {
        let sha256:String,mechanism:A2MainCMUnlitSyncMechanism
        fileprivate let inode:ino_t,device:dev_t
    }
    enum Fault:Equatable {case writeEINTR,shortWrite,fullSyncEIO,fullSyncEINVAL,fullSyncENOTSUP,closeFileEIO,directorySyncEIO,closeDirectoryEIO}
    #if COSCAM_A2_MAIN_CM_UNLIT_HOST_TEST
    private final class FaultBox:@unchecked Sendable {let lock=NSLock();var fault:Fault?}
    private static let faultBox=FaultBox()
    static var nextFault:Fault? {
        get {faultBox.lock.lock();defer{faultBox.lock.unlock()};return faultBox.fault}
        set {faultBox.lock.lock();faultBox.fault=newValue;faultBox.lock.unlock()}
    }
    private static func takeFault()->Fault? {faultBox.lock.lock();defer{faultBox.lock.unlock()};let value=faultBox.fault;faultBox.fault=nil;return value}
    #endif
    static func writeExclusive(_ data:Data,file:URL)->Result<Receipt,Failure> {
        #if COSCAM_A2_MAIN_CM_UNLIT_HOST_TEST
        let fault=takeFault()
        #else
        let fault:Fault?=nil
        #endif
        let fd=Darwin.open(file.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard fd>=0 else{return .failure(.init(stage:"exclusiveCreate",code:errno,filePresent:present(file),closeError:nil))}
        func fail(_ stage:String,_ code:Int32)->Result<Receipt,Failure> {
            let result=Darwin.close(fd),closeCode:Int32?=result==0 ? nil:errno
            return .failure(.init(stage:stage,code:code,filePresent:true,closeError:closeCode))
        }
        // A short write, EINTR or any other write error is terminal. No retry.
        let written:Int=data.withUnsafeBytes { bytes in
            guard let base=bytes.baseAddress else{return 0}
            if fault == .writeEINTR {errno=EINTR;return -1}
            let count=fault == .shortWrite ? max(0,bytes.count-1):bytes.count
            return Darwin.write(fd,base,count)
        }
        guard written>=0 else{return fail("write",errno)}
        guard written==data.count else{return fail("shortWrite",EIO)}
        var syncResult:Int32
        if fault == .fullSyncEIO {syncResult = -1;errno=EIO}
        else if fault == .fullSyncEINVAL {syncResult = -1;errno=EINVAL}
        else if fault == .fullSyncENOTSUP {syncResult = -1;errno=ENOTSUP}
        else {syncResult=fcntl(fd,F_FULLFSYNC)}
        var mechanism="F_FULLFSYNC",fallback:Int32?
        if syncResult != 0 {
            let code=errno
            guard code==ENOTSUP || code==EOPNOTSUPP else{return fail("fullSyncFile",code)}
            guard fsync(fd)==0 else{return fail("fallbackFsyncFile",errno)}
            mechanism="fsync";fallback=code
        }
        var info=stat()
        guard fstat(fd,&info)==0 else{return fail("fstat",errno)}
        let closed=Darwin.close(fd)
        guard closed==0,fault != .closeFileEIO else {
            return .failure(.init(stage:"closeFile",code:fault == .closeFileEIO ? EIO:errno,filePresent:true,closeError:nil))
        }
        let directory=Darwin.open(file.deletingLastPathComponent().path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard directory>=0 else{return .failure(.init(stage:"openDirectory",code:errno,filePresent:true,closeError:nil))}
        let directorySync:Int32
        if fault == .directorySyncEIO {directorySync = -1;errno=EIO}else {directorySync=fsync(directory)}
        let syncError=errno,dirClose=Darwin.close(directory),closeError=errno
        guard directorySync==0 else{return .failure(.init(stage:"fsyncDirectory",code:syncError,filePresent:true,closeError:dirClose==0 ? nil:closeError))}
        guard dirClose==0,fault != .closeDirectoryEIO else {
            return .failure(.init(stage:"closeDirectory",code:fault == .closeDirectoryEIO ? EIO:closeError,filePresent:true,closeError:nil))
        }
        return .success(.init(sha256:A2MainCMUnlitHash.of(data),
            mechanism:.init(fileSync:mechanism,directorySync:"fsync",fallbackErrno:fallback),inode:info.st_ino,device:info.st_dev))
    }
    static func present(_ file:URL)->Bool {var info=stat();return lstat(file.path,&info)==0}
    static func realDirectory(_ directory:URL)->Bool {var info=stat();return lstat(directory.path,&info)==0 && (info.st_mode&S_IFMT)==S_IFDIR}
    static func makeDirectory(_ directory:URL)->Result<Void,Failure> {
        let result=mkdir(directory.path,S_IRWXU)
        guard result==0 || errno==EEXIST else{return .failure(.init(stage:"mkdir",code:errno,filePresent:false,closeError:nil))}
        guard realDirectory(directory) else{return .failure(.init(stage:"directoryIdentity",code:ELOOP,filePresent:true,closeError:nil))}
        return .success(())
    }
    static func boundedRead(_ file:URL,limit:Int=4096,identity:(ino_t,dev_t)?=nil)->Data? {
        let fd=Darwin.open(file.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{return nil}
        var info=stat()
        guard fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG,info.st_size>0,info.st_size<=limit,
              identity.map({info.st_ino==$0.0 && info.st_dev==$0.1}) ?? true else{_ = Darwin.close(fd);return nil}
        var data=Data(),buffer=[UInt8](repeating:0,count:min(4096,limit))
        while data.count<=limit {
            let n=Darwin.read(fd,&buffer,min(buffer.count,limit+1-data.count))
            if n<0 {_ = Darwin.close(fd);return nil}
            if n==0 {break};data.append(contentsOf:buffer.prefix(n))
        }
        guard Darwin.close(fd)==0,data.count<=limit else{return nil}
        return data
    }
}

struct A2MainCMUnlitPolicy:Encodable,Equatable,Sendable {
    let operationUUID:UUID,operationID:String,integrationVersion:String,parentProducerManifestSHA256:String
    let expectedPeerCount:Int,maximumContexts:Int,requestSeconds:Double,spacingSeconds:Double,observationSeconds:Double,startupPollSeconds:Double
    static let fixed=Self(operationUUID:UUID(uuidString:"C92F8F5E-36F2-4250-898D-7D67A3680D23")!,
        operationID:"main-cm-unlit-durable-identity-r12-two-context-1",integrationVersion:"r12-main-cm-unlit-durable-identity-v1",
        parentProducerManifestSHA256:"97e7ed0652c49c015667389c8bdb964361569601956c3700b7a88f03efc55811",
        expectedPeerCount:3,maximumContexts:2,requestSeconds:15,spacingSeconds:1,observationSeconds:40,startupPollSeconds:0.1)
    var digest:String {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return (try? encoder.encode(self)).map(A2MainCMUnlitHash.of) ?? "encodingFailed"
    }
}
struct A2MainCMUnlitCodeIdentity:Encodable,Equatable,Sendable {
    let protocolCandidate:String,codeImageLCUUID:String,bundleIdentifier:String,bundleVersion:String
    let pid:Int32,processUUID:UUID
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
    static func actual(candidate:String)->Self? {
        guard let identity=actualContainingCodeUUID(),!candidate.isEmpty,
              let bundle=Bundle.main.bundleIdentifier,!bundle.isEmpty,
              let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,!version.isEmpty else{return nil}
        return .init(protocolCandidate:candidate,codeImageLCUUID:identity,bundleIdentifier:bundle,bundleVersion:version,
            pid:getpid(),processUUID:UUID())
    }
}
struct A2MainCMUnlitStartup:Sendable {
    let root:URL,identity:A2MainCMUnlitCodeIdentity,startupFile:URL,startupSHA256:String,existingIntent:Bool
    fileprivate init(root:URL,identity:A2MainCMUnlitCodeIdentity,startupFile:URL,startupSHA256:String,existingIntent:Bool) {
        self.root=root;self.identity=identity;self.startupFile=startupFile;self.startupSHA256=startupSHA256;self.existingIntent=existingIntent
    }
}
@MainActor enum A2MainCMUnlitProcess {
    private static var initialized=false
    private(set) static var current:A2MainCMUnlitStartup?
    private(set) static var failure:String?
    static func initialize(candidate:String) {
        guard !initialized else{return};initialized=true
        guard let identity=A2MainCMUnlitCodeIdentity.actual(candidate:candidate) else{failure="actualCodeIdentityUnavailable";return}
        do {current=try capture(baseRoot:FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0],identity:identity)}
        catch {failure=String(describing:error)}
    }
    // Platform metadata may be controlled by host fixtures. Production enters
    // only through initialize's actual code-containing-image/Bundle/PID observation above.
    static func capture(baseRoot:URL,identity:A2MainCMUnlitCodeIdentity)throws->A2MainCMUnlitStartup {
        guard identity.pid==getpid(),identity.codeImageLCUUID.utf8.count==36,
              let codeUUID=UUID(uuidString:identity.codeImageLCUUID),codeUUID.uuidString != "00000000-0000-0000-0000-000000000000",
              !identity.protocolCandidate.isEmpty,identity.protocolCandidate.utf8.count<=512,
              !identity.bundleIdentifier.isEmpty,!identity.bundleVersion.isEmpty else{throw A2MainCMUnlitStorageError.invalidIdentity}
        let root=baseRoot.appendingPathComponent("A2MainCMUnlit-v1",isDirectory:true)
            .appendingPathComponent(A2MainCMUnlitPolicy.fixed.operationUUID.uuidString,isDirectory:true)
        for directory in [baseRoot,root.deletingLastPathComponent(),root] {
            if case .failure(let error)=A2MainCMUnlitIO.makeDirectory(directory) {throw error}
        }
        let startup=root.appendingPathComponent("startup",isDirectory:true)
        if case .failure(let error)=A2MainCMUnlitIO.makeDirectory(startup) {throw error}
        let fd=Darwin.open(startup.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw A2MainCMUnlitStorageError.directoryUnavailable}
        guard flock(fd,LOCK_EX|LOCK_NB)==0 else{_ = Darwin.close(fd);throw A2MainCMUnlitStorageError.directoryUnavailable}
        var lockOpen=true;defer {if lockOpen {_ = Darwin.close(fd)}}
        guard try FileManager.default.contentsOfDirectory(atPath:startup.path).count<16 else{throw A2MainCMUnlitStorageError.startupCap}
        let intent=root.appendingPathComponent("intent.json")
        var info=stat();let found=lstat(intent.path,&info)
        guard found==0 || errno==ENOENT else{throw A2MainCMUnlitStorageError.directoryUnavailable}
        let file=startup.appendingPathComponent(String(identity.pid)+"-"+identity.processUUID.uuidString+".json")
        let record:[String:Any]=["schema":"coscam-main-cm-unlit-startup-v1","protocolCandidate":identity.protocolCandidate,
            "codeImageLCUUID":identity.codeImageLCUUID,"codeImageLCUUIDSource":"#dsohandle","bundleIdentifier":identity.bundleIdentifier,"bundleVersion":identity.bundleVersion,
            "pid":identity.pid,"processUUID":identity.processUUID.uuidString,"policyDigest":A2MainCMUnlitPolicy.fixed.digest,
            "existingIntent":found==0,"route":"exclusiveMainCMUnlit","argumentsAreAuthority":false]
        let receipt=try A2MainCMUnlitIO.writeCheckedJSON(record,file:file)
        lockOpen=false
        guard Darwin.close(fd)==0 else{throw A2MainCMUnlitStorageError.directoryUnavailable}
        return .init(root:root,identity:identity,startupFile:file,startupSHA256:receipt.sha256,existingIntent:found==0)
    }
}
enum A2MainCMUnlitStorageError:Error {case invalidIdentity,directoryUnavailable,startupCap,existingIntent,alreadyConsumed,readback,duplicateWrite}
extension A2MainCMUnlitIO {
    static func writeCheckedJSON(_ object:[String:Any],file:URL)throws->Receipt {
        let data=try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys])
        switch writeExclusive(data,file:file) {
        case .failure(let error):throw error
        case .success(let receipt):
            guard let read=boundedRead(file,limit:1_048_576,identity:(receipt.inode,receipt.device)),
                  A2MainCMUnlitHash.of(read)==receipt.sha256 else{throw A2MainCMUnlitStorageError.readback}
            return receipt
        }
    }
}
struct A2MainCMUnlitIntent:Encodable,Sendable {
    let schema:String,policy:A2MainCMUnlitPolicy,policyDigest:String,code:A2MainCMUnlitCodeIdentity
    let selection:A2GroupSelection,shootingSetID:String,requestedCamera:[String:String]
    let firstAttemptID:UUID,secondAttemptID:UUID,stopRequestID:UUID
    let reservedHost:Double,observationDeadlineHost:Double,startupSHA256:String
}
@MainActor final class A2MainCMUnlitReservation {
    let startup:A2MainCMUnlitStartup,intent:A2MainCMUnlitIntent,file:URL,receipt:A2MainCMUnlitIO.Receipt
    private(set) var consumed=false
    private var attemptedNames=Set<String>()
    private init(startup:A2MainCMUnlitStartup,intent:A2MainCMUnlitIntent,file:URL,receipt:A2MainCMUnlitIO.Receipt) {
        self.startup=startup;self.intent=intent;self.file=file;self.receipt=receipt
    }
    static func reserve(startup:A2MainCMUnlitStartup,selection:A2GroupSelection,setID:String,
        requestedCamera:[String:String],at host:Double)throws->A2MainCMUnlitReservation {
        let policy=A2MainCMUnlitPolicy.fixed
        guard !startup.existingIntent,selection.expectedCount==policy.expectedPeerCount,!setID.isEmpty,
              host.isFinite,host>=0,startup.identity.pid==getpid(),
              let startupBytes=A2MainCMUnlitIO.boundedRead(startup.startupFile,limit:65_536),
              A2MainCMUnlitHash.of(startupBytes)==startup.startupSHA256 else{throw A2MainCMUnlitStorageError.invalidIdentity}
        try selection.validate()
        let intent=A2MainCMUnlitIntent(schema:"coscam-main-cm-unlit-intent-v1",policy:policy,policyDigest:policy.digest,
            code:startup.identity,selection:selection,shootingSetID:setID,requestedCamera:requestedCamera,
            firstAttemptID:UUID(),secondAttemptID:UUID(),stopRequestID:UUID(),reservedHost:host,
            observationDeadlineHost:host+policy.observationSeconds,startupSHA256:startup.startupSHA256)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];let bytes=try encoder.encode(intent)
        let file=startup.root.appendingPathComponent("intent.json")
        switch A2MainCMUnlitIO.writeExclusive(bytes,file:file) {
        case .failure(let error):throw error
        case .success(let receipt):
            guard let read=A2MainCMUnlitIO.boundedRead(file,limit:65_536,identity:(receipt.inode,receipt.device)),
                  A2MainCMUnlitHash.of(read)==receipt.sha256 else{throw A2MainCMUnlitStorageError.readback}
            return .init(startup:startup,intent:intent,file:file,receipt:receipt)
        }
    }
    func consume()throws {
        guard !consumed else{throw A2MainCMUnlitStorageError.alreadyConsumed};consumed=true
        guard let data=A2MainCMUnlitIO.boundedRead(file,limit:65_536,identity:(receipt.inode,receipt.device)),
              A2MainCMUnlitHash.of(data)==receipt.sha256 else{throw A2MainCMUnlitStorageError.readback}
        _=try write("consumed.json",object:["schema":"coscam-main-cm-unlit-consumed-v1","intentSHA256":receipt.sha256,
            "pid":intent.code.pid,"processUUID":intent.code.processUUID.uuidString,"claimNotResumable":true])
    }
    @discardableResult func write(_ name:String,object:[String:Any])throws->String {
        guard !name.contains("/"),attemptedNames.insert(name).inserted else{throw A2MainCMUnlitStorageError.duplicateWrite}
        return try A2MainCMUnlitIO.writeCheckedJSON(object,file:startup.root.appendingPathComponent(name)).sha256
    }
}
#endif
