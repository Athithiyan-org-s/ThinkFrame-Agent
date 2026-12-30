import SwiftUI
#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import UIKit

private struct CameraPicker: UIViewControllerRepresentable {
    let finish:(Data?,String)->Void
    func makeCoordinator()->Coordinator { Coordinator(finish) }
    func makeUIViewController(context:Context)->UIImagePickerController {
        let picker=UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate=context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIImagePickerController,context:Context) {}

    final class Coordinator:NSObject,UIImagePickerControllerDelegate,UINavigationControllerDelegate {
        let finish:(Data?,String)->Void
        init(_ finish:@escaping(Data?,String)->Void){self.finish=finish}
        func imagePickerControllerDidCancel(_ picker:UIImagePickerController){
            finish(nil,"Capture cancelled.")
        }
        func imagePickerController(_ picker:UIImagePickerController,
            didFinishPickingMediaWithInfo info:[UIImagePickerController.InfoKey:Any]) {
            guard let image=info[.originalImage] as? UIImage,
                let frame=image.cgImage,frame.width>0,frame.height>0,
                frame.width<=16384,frame.height<=16384,frame.width*frame.height<=64000000,
                image.size.width>0,image.size.height>0 else {
                finish(nil,"Unsupported camera image.");return
            }
            // Draw the oriented pixels into a new surface without source metadata.
            let ratio=min(image.scale,1920/max(image.size.width,image.size.height))
            let size=CGSize(width:max(1,(image.size.width*ratio).rounded()),
                            height:max(1,(image.size.height*ratio).rounded()))
            let format=UIGraphicsImageRendererFormat()
            format.scale=1
            format.opaque=true
            format.preferredRange = .standard
            let data=UIGraphicsImageRenderer(size:size,format:format).pngData { _ in
                image.draw(in:CGRect(origin:.zero,size:size))
            }
            guard (1...33554432).contains(data.count) else {
                finish(nil,"Unable to prepare a bounded PNG.");return
            }
            finish(data,"Review the resized PNG before uploading.")
        }
    }
}

struct CameraDraft:View {
    let review:(Data)->Void
    @State private var draft:Data?
    @State private var showing=false
    @State private var requesting=false
    @State private var message=""
    var body:some View {
        if let draft,let image=UIImage(data:draft) {
            Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:280).accessibilityLabel("Camera preview")
            Button("Review photo upload"){review(draft)}
            Button("Discard photo"){self.draft=nil;message=""}
        } else if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Text("Take a photo for a private preview. Only resized pixels are uploaded after confirmation.")
            Button("Open camera"){requesting=true}
                .disabled(requesting)
                .task(id:requesting) {
                    guard requesting else{return}
                    let allowed=await AVCaptureDevice.requestAccess(for:.video)
                    guard !Task.isCancelled else{return}
                    requesting=false
                    guard allowed, UIImagePickerController.isSourceTypeAvailable(.camera) else {
                        message="Camera unavailable or denied. Check camera access in Settings.";return
                    }
                    showing=true
                }
                .fullScreenCover(isPresented:$showing) {
                    CameraPicker { data,note in
                        draft=data;message=note;showing=false
                    }.ignoresSafeArea()
                }
        } else {
            Text("Camera unavailable. Choose an existing image instead.")
        }
        if !message.isEmpty { Text(message) }
    }
}
#endif
