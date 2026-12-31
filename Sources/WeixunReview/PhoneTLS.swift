import Foundation
import Network
import Security
import CryptoKit
import SystemConfiguration
import ReviewCore

/// The signer exists only during issuance. A trusted phone can authenticate this
/// Mac's leaf again without leaving a reusable certificate authority on disk.
struct PhoneTLS: Codable {
    let address:String
    let dns:String?
    let root:Data
    let leaf:Data
    private let key:Data
    let expiry:Date

    static var localName:String? {
        guard let raw=SCDynamicStoreCopyLocalHostName(nil) as String? else{return nil}
        let name=raw.lowercased()
        guard name.range(of:"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$",options:.regularExpression) != nil else{return nil}
        return name+".local"
    }
    var fingerprint:String {SHA256.hash(data:root).map{String(format:"%02X",$0)}.joined(separator:":")}
    var shortID:String {String(fingerprint.replacingOccurrences(of:":",with:"").prefix(10))}
    func identity() throws -> SecIdentity {
        let attrs=[kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPrivate] as CFDictionary
        guard let cert=SecCertificateCreateWithData(nil,leaf as CFData),
              let secret=SecKeyCreateWithData(key as CFData,attrs,nil),
              let identity=SecIdentityCreate(nil,cert,secret) else {throw Issue("无法读取本机审片证书")}
        return identity
    }
    func host(for ip:String)throws->String {
        if ip==address{return ip}
        guard let dns,dns==Self.localName else{throw Issue("网络地址和电脑名称已改变，请更新手机证书")}
        return dns
    }
    // This is the only file offered to Finder. It never contains a private key.
    func publicFile(in directory:URL) throws -> URL {
        let folder=directory.appendingPathComponent("手机审片证书",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let file=folder.appendingPathComponent("Weixun-Review-\(shortID).cer")
        try root.write(to:file,options:.atomic)
        return file
    }

    static func load(address:String,renew:Bool=false,testing:Bool=false)throws->PhoneTLS {
        if testing {return try issue(address:address,dns:nil)}
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"studio.weixun.review.https",
            kSecAttrAccount as String:"phone-server-v1",kSecAttrSynchronizable as String:false]
        var lookup=query
        lookup[kSecReturnData as String]=true
        var existing:CFTypeRef?
        let status=SecItemCopyMatching(lookup as CFDictionary,&existing)
        guard status==errSecSuccess || status==errSecItemNotFound else {throw Issue("无法读取本机钥匙串，未开启手机审片")}
        if status==errSecSuccess && !renew {
            guard let data=existing as? Data,let saved=try? PropertyListDecoder().decode(Self.self,from:data) else {
                throw Issue("本机审片证书损坏，请更新手机证书")
            }
            guard saved.expiry>Date() else {throw Issue("手机证书已到期，请更新手机证书")}
            return saved
        }
        let material=try issue(address:address,dns:localName)
        let data=try PropertyListEncoder().encode(material)
        let result:OSStatus
        if status==errSecItemNotFound {
            var item=query
            item[kSecAttrLabel as String]="微醺审片台 · 手机审片 TLS"
            item[kSecValueData as String]=data
            result=SecItemAdd(item as CFDictionary,nil)
        }else{
            result=SecItemUpdate(query as CFDictionary,[kSecValueData:data] as CFDictionary)
        }
        guard result==errSecSuccess else{throw Issue("本机钥匙串保存失败，未开启共享")}
        return material
    }

    // Use the system OpenSSL tools. Private material travels through anonymous
    // pipes only. The temporary directory holds a public CSR, CA and extensions.
    private static func issue(address:String,dns:String?)throws->PhoneTLS {
        guard IPv4Address(address) != nil else {throw Issue("无法确定本机网络地址")}
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent("review-cert-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:dir)}
        func run(_ args:[String],_ input:Data=Data())throws->Data {
            let p=Process(), stdin=Pipe(),stdout=Pipe()
            p.executableURL=URL(fileURLWithPath:"/usr/bin/openssl")
            p.currentDirectoryURL=dir
            p.arguments=args
            p.environment=["PATH":"/usr/bin:/bin","LC_ALL":"C"]
            p.standardInput=stdin;p.standardOutput=stdout;p.standardError=FileHandle.nullDevice
            try p.run()
            try stdin.fileHandleForWriting.write(contentsOf:input)
            try stdin.fileHandleForWriting.close()
            let result=stdout.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus==0 else{throw Issue("本机未能生成审片证书，请检查系统 OpenSSL 工具")}
            return result
        }
        let name="Weixun Review "+String(UUID().uuidString.prefix(8))
        var caKey=try run(["genrsa","2048"])
        defer{caKey.resetBytes(in:0..<caKey.count)}
        _=try run(["req","-new","-x509","-sha256","-days","400","-subj","/CN="+name,
                   "-addext","basicConstraints=critical,CA:TRUE,pathlen:0",
                   "-addext","keyUsage=critical,keyCertSign","-addext","subjectKeyIdentifier=hash",
                   "-key","/dev/stdin","-out","issuer.pem"],caKey)
        let serverKey=try run(["genrsa","2048"])
        _=try run(["req","-new","-sha256","-subj","/CN="+(dns ?? address),"-key","/dev/stdin","-out","request.csr"],serverKey)
        let alt="IP:"+address+(dns.map{",DNS:"+$0} ?? "")
        let ext="""
        basicConstraints=critical,CA:FALSE
        keyUsage=critical,digitalSignature,keyEncipherment
        extendedKeyUsage=serverAuth
        subjectAltName=\(alt)
        subjectKeyIdentifier=hash
        authorityKeyIdentifier=keyid
        """
        try ext.write(to:dir.appendingPathComponent("ext.cnf"),atomically:true,encoding:.utf8)
        let cert=try run(["x509","-req","-sha256","-days","365","-in","request.csr","-CA","issuer.pem",
                          "-CAkey","/dev/stdin","-set_serial","0x"+UUID().uuidString.replacingOccurrences(of:"-",with:""),
                          "-extfile","ext.cnf","-outform","DER"],caKey)
        let root=try run(["x509","-in","issuer.pem","-outform","DER"])
        let key=try run(["rsa","-outform","DER"],serverKey)
        let result=Self(address:address,dns:dns,root:root,leaf:cert,key:key,expiry:Date().addingTimeInterval(365*86400-120))
        _=try result.identity()
        return result
    }
}
