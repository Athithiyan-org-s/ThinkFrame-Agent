import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import AVFoundation

private func thumbnail(_ bytes:Data, suffix:String, side:Int, grayscale:Bool) throws -> Data {
    guard let source=CGImageSourceCreateWithData(bytes as CFData,nil),
          CGImageSourceGetCount(source)==1,let type=CGImageSourceGetType(source),
          (UTType(type as String)?.preferredMIMEType==PrivateMedia.types[suffix] || (suffix=="bmp" && UTType(type as String)==UTType.bmp)),
          let props=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
          let width=props[kCGImagePropertyPixelWidth] as? Int,
          let height=props[kCGImagePropertyPixelHeight] as? Int,
          (1...8192).contains(width),(1...8192).contains(height),width*height<=24000000
    else {throw APIError.invalidResponse}
    let bound=min(max(width,height),side)
    let settings:[CFString:Any]=[kCGImageSourceCreateThumbnailWithTransform:true,
        kCGImageSourceThumbnailMaxPixelSize:bound,kCGImageSourceCreateThumbnailFromImageAlways:true]
    guard let frame=CGImageSourceCreateThumbnailAtIndex(source,0,settings as CFDictionary),
          max(frame.width,frame.height)<=side else{throw APIError.invalidResponse}
    return try renderPixels(frame,grayscale:grayscale)
}

private func renderPixels(_ frame:CGImage,grayscale:Bool)throws->Data{
    // Render only pixels. Do not copy EXIF location, camera or user metadata.
    let colors=grayscale ? CGColorSpaceCreateDeviceGray():CGColorSpaceCreateDeviceRGB()
    guard let context=CGContext(data:nil,width:frame.width,height:frame.height,bitsPerComponent:8,
          bytesPerRow:0,space:colors,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
    else{throw APIError.unavailable}
    context.draw(frame,in:CGRect(x:0,y:0,width:frame.width,height:frame.height))
    let output=NSMutableData()
    guard let image=context.makeImage(),let dest=CGImageDestinationCreateWithData(
        output,UTType.png.identifier as CFString,1,nil) else{throw APIError.unavailable}
    CGImageDestinationAddImage(dest,image,nil)
    guard CGImageDestinationFinalize(dest),output.length<=33554432 else{throw APIError.unavailable}
    return output as Data
}

private final class MovieSource:NSObject,AVAssetResourceLoaderDelegate {
    let url:URL
    let bytes:Data
    let suffix:String
    init(_ url:URL,_ bytes:Data,_ suffix:String){self.url=url;self.bytes=bytes;self.suffix=suffix;super.init()}

    func resourceLoader(_ resourceLoader:AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request:AVAssetResourceLoadingRequest)->Bool{
        guard request.request.url==url else{return false}
        if let info=request.contentInformationRequest {
            info.contentType=(suffix=="mov" ? UTType.quickTimeMovie:UTType.mpeg4Movie).identifier
            info.contentLength=Int64(bytes.count)
            info.isByteRangeAccessSupported=true
        }
        if let data=request.dataRequest {
            let offset=data.currentOffset
            guard offset>=0,offset<Int64(bytes.count),data.requestedLength>=0 else {
                request.finishLoading(with:APIError.invalidResponse);return true
            }
            let begin=Int(offset)
            let count=data.requestsAllDataToEndOfResource ? bytes.count-begin:min(bytes.count-begin,data.requestedLength)
            data.respond(with:bytes.subdata(in:begin..<(begin+count)))
        }
        request.finishLoading()
        return true
    }
}

private func captureFrame(_ raw:Data,suffix:String,offset:Int,side:Int,gray:Bool) async throws -> Data {
    guard (12...33554432).contains(raw.count),raw[4..<8]==Data("ftyp".utf8),
          (0..<600000).contains(offset),let url=URL(string:"tfmovie://memory/clip."+suffix)
    else {throw APIError.invalidResponse}
    let source=MovieSource(url,raw,suffix)
    let asset=AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
    asset.resourceLoader.setDelegate(source,queue:DispatchQueue(label:"org.thinkframe.frame"))
    defer {asset.resourceLoader.setDelegate(nil,queue:nil);withExtendedLifetime(source){}}
    let duration=try await asset.load(.duration).seconds
    guard duration.isFinite,duration<=600,Double(offset)<duration*1000,
          let video=try await asset.loadTracks(withMediaType:.video).first else{throw APIError.invalidResponse}
    let size=try await video.load(.naturalSize)
    guard size.width>0,size.height>0,max(size.width,size.height)<=4096,size.width*size.height<=8847360
    else {throw APIError.invalidResponse}
    let generator=AVAssetImageGenerator(asset:asset)
    generator.appliesPreferredTrackTransform=true
    generator.maximumSize=CGSize(width:side,height:side)
    generator.requestedTimeToleranceBefore=CMTime(value:100,timescale:1000)
    generator.requestedTimeToleranceAfter=generator.requestedTimeToleranceBefore
    try Task.checkCancellation()
    let frame=try await generator.image(at:CMTime(value:Int64(offset),timescale:1000)).image
    guard max(frame.width,frame.height)<=side else{throw APIError.invalidResponse}
    return try renderPixels(frame,grayscale:gray)
}

private func speechClip(_ data:Data, start:Int, seconds:Int, normalize:Bool)throws->Data{
    func u16(_ i:Int)->Int {Int(data[i]) | Int(data[i+1])<<8}
    func u32(_ i:Int)->Int {u16(i) | u16(i+2)<<16}
    func tag(_ i:Int)->String {String(decoding:data[i..<(i+4)],as:UTF8.self)}
    guard data.count>=44,tag(0)=="RIFF",tag(8)=="WAVE",u32(4)+8==data.count,
          (0...2200).contains(start),(1...20).contains(seconds) else{throw APIError.invalidResponse}
    var p=12,format=0,samples=0,length=0,count=0
    while p<data.count {
        guard count<256,p+8<=data.count else{throw APIError.invalidResponse}
        let size=u32(p+4)
        let next=p+8+size+size%2
        guard next<=data.count else{throw APIError.invalidResponse}
        if tag(p)=="fmt "{
            guard format==0,size>=16,u16(p+8)==1,u16(p+22)==16 else{throw APIError.invalidResponse}
            format=p+8
        }else if tag(p)=="data"{
            guard samples==0 else{throw APIError.invalidResponse}
            samples=p+8;length=size
        }
        count+=1;p=next
    }
    guard format>0,samples>0 else{throw APIError.invalidResponse}
    let tracks=u16(format+2),rate=u32(format+4)
    guard (1...2).contains(tracks),(8000...48000).contains(rate),u16(format+12)==tracks*2,
          u32(format+8)==rate*tracks*2,length%(tracks*2)==0 else{throw APIError.invalidResponse}
    let frames=min(seconds*rate,length/(2*tracks)-start*rate)
    guard frames*4>=rate else{throw APIError.invalidResponse}
    func sample(_ offset:Int)->Int {Int(Int16(bitPattern:UInt16(u16(offset))))}
    var pcm=[Int16](repeating:0,count:frames)
    var peak=0
    for i in 0..<frames {
        let offset=samples+(i+start*rate)*tracks*2
        let value=tracks==1 ? sample(offset):(sample(offset)+sample(offset+2))/2
        pcm[i]=Int16(value);peak=max(peak,abs(value))
    }
    if normalize && peak>0 {
        for i in pcm.indices { pcm[i]=Int16(Int(pcm[i])*31128/peak) }
    }
    var out=Data("RIFF".utf8)
    func word(_ n:Int){var v=UInt32(n).littleEndian;withUnsafeBytes(of:&v){out.append(contentsOf:$0)}}
    word(36+2*frames);out.append(Data("WAVEfmt ".utf8));word(16);word(65537)
    word(rate);word(2*rate);word((16<<16)+2);out.append(Data("data".utf8));word(2*frames)
    pcm.withUnsafeBytes{out.append(contentsOf:$0)}
    return out
}

struct MediaDraft:View {
    let api:NativeAPI
    let row:PrivateMedia
    var generated:Data? = nil
    let export:(Data,String)->Void
    let upload:(Data,String)->Void
    @State private var side=960
    @State private var gray=false
    @State private var start="0"
    @State private var length=20
    @State private var normalize=false
    @State private var preview:Data?
    @State private var player:AVAudioPlayer?
    @State private var busy=false
    @State private var message=""
    @State private var active:Task<Void,Never>?
    private var audio:Bool {row.suffix=="wav"}
    private var movie:Bool {["mp4","mov"].contains(row.suffix)}
    private var filename:String {audio ? "thinkframe-clip.wav":movie ? "thinkframe-frame.png":"thinkframe-image.png"}
    private func clear(){player?.stop();player=nil;preview=nil;message=""}

    var body:some View {
        DisclosureGroup(audio ? "Create speech clip":movie ? "Capture a frame":"Resize private image"){
            if audio {
                Text("16-bit PCM WAV at 8–48 kHz. The output is mono and stops at the end of the source.")
                TextField("Start in whole seconds",text:$start).keyboardType(.numberPad)
                Stepper("Up to \(length) seconds",value:$length,in:1...20)
                Toggle("Normalize peak to 95%",isOn:$normalize)
            }else{
                if movie {
                    Text("Select a nearby frame in an MP4 or compatible MOV up to ten minutes. Codec support depends on your device.")
                    TextField("Time in milliseconds",text:$start).keyboardType(.numberPad)
                }
                Picker("Longest side",selection:$side){
                    ForEach([320,640,960,1280,1920],id:\.self){Text("\($0) px").tag($0)}
                }
                Toggle("Grayscale",isOn:$gray)
            }
            Button(generated==nil ? "Download and process on device":"Preview on device"){render()}
            if busy{ProgressView()}
            if !message.isEmpty{Text(message)}
            if let preview{
                if audio{
                    Button("Play preview"){player?.currentTime=0;player?.play()}
                    Button("Stop preview"){player?.stop()}
                }else if let image=UIImage(data:preview){
                    Image(uiImage:image).resizable().scaledToFit().accessibilityLabel("Edited image")
                }
                Button("Export copy"){export(preview,filename)}
                Button("Save as new private file"){upload(preview,filename)}
                Button("Discard preview"){clear()}
            }
        }.disabled(busy)
        .onChange(of:side){_,_ in clear()}.onChange(of:gray){_,_ in clear()}
        .onChange(of:start){_,_ in clear()}.onChange(of:length){_,_ in clear()}
        .onChange(of:normalize){_,_ in clear()}
        .onDisappear{active?.cancel();clear()}
    }

    private func render(){
        guard !busy else{return}
        clear();busy=true
        let size=side,mono=gray,offset=Int(start) ?? -1,duration=length,boost=normalize,file=row
        active=Task { @MainActor in
            defer{busy=false;active=nil}
            do{
                let raw:Data
                if let generated { raw=generated }
                else { raw=try await api.mediaObject(file.workspace_id,file.actor_id,file,"download",nil) }
                try Task.checkCancellation()
                let bytes=try await Task.detached {
                    if file.suffix=="wav"{return try speechClip(raw,start:offset,seconds:duration,normalize:boost)}
                    if ["mp4","mov"].contains(file.suffix){return try await captureFrame(raw,suffix:file.suffix,offset:offset,side:size,gray:mono)}
                    return try thumbnail(raw,suffix:file.suffix,side:size,grayscale:mono)
                }.value
                guard try await api.approvalIdentity()==file.actor_id,!Task.isCancelled else{return}
                if audio{player=try AVAudioPlayer(data:bytes)}
                preview=bytes
            }catch{message="Could not create preview. Check format, dimensions, time range and access."}
        }
    }
}
