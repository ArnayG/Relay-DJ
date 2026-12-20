import AppKit
import WebKit

// The local WebGPU canvas is behind an AppKit overlay. No screen readback,
// audio data, track metadata, local server, remote navigation or lyric text.
final class ThreeStage:NSObject,WKScriptMessageHandler,WKNavigationDelegate {
    weak var stage:Stage?
    weak var view:WKWebView?
    private var ready=false,pending=false,failed=false,painted=0
    private var next=0.0,starting=0.0
    private(set) var backend=""
    private var last=0
    private var request=0
    private var attempted=false
    func install(_ layer:Stage) {
        guard !attempted,let parent=layer.superview else{return}
        attempted=true
        guard let file=Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"Projector") else{return}
        let c=WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.add(self,name:"relay")
        let web=WKWebView(frame:layer.frame,configuration:c)
        web.navigationDelegate=self;web.autoresizingMask=[.width,.height]
        web.underPageBackgroundColor = .black
        parent.addSubview(web,positioned:.below,relativeTo:layer)
        stage=layer;view=web
        web.loadFileURL(file,allowingReadAccessTo:file.deletingLastPathComponent())
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        let src=Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"Projector")
        decisionHandler(action.request.url?.isFileURL==true && action.request.url==src ? .allow:.cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){failed=true;ready=false}
    func userContentController(_ c:WKUserContentController,didReceive message:WKScriptMessage){
        guard message.frameInfo.isMainFrame,let s=message.body as? String else{return}
        if s.hasPrefix("fail:"){failed=true;ready=false}
        if s=="ready:WebGPU" || s=="ready:WebGL" {ready=true;backend=String(s.dropFirst(6))}
        if s=="painted:\(last)" {painted=last}
        stage?.needsDisplay=true
    }
    func frame(_ layer:Stage,id:Int,at seconds:Double,beat:Double,hit:Double,
               levels:SIMD3<Double>,cross:Double,shot:VJShot?,clock:Double,pressure:Bool,reduced:Bool,score:VideoCue?=nil)->Bool {
        guard !failed,layer.previewTime==nil,layer.window?.isVisible==true else{return false}
        if view==nil {
            // Defer creation until after drawRect has finished enumerating subviews.
            if !attempted {DispatchQueue.main.async{[weak self,weak layer] in if let layer {self?.install(layer)}}}
            return false
        }
        guard ready,let web=view else{return false}
        if last != id {last=id;next=0;painted=0;starting=clock}
        if !pending && clock>=next {
            let taps:[[Double]]
            if let shot,shot.kind==36,let part=layer.booth?.decks[shot.to].edit?.pitchPerformance {
                taps=part.taps.map{[$0.at,Double($0.pad),$0.velocity]}
            }else{taps=[]}
            let value:[String:Any]=["scene":id,"seconds":seconds,"beat":beat,"hit":hit,"low":levels.x,
                "mid":levels.y,"high":levels.z,"cross":cross,"progress":shot?.position ?? 0,
                "move":shot?.kind ?? -1,"beats":shot?.beats ?? 16,"taps":taps,"pressure":pressure,"reduced":reduced,
                "take":score?.take ?? 0,"grade":score?.colors[1] ?? -1,
                "aspect":Double(layer.bounds.width/max(1,layer.bounds.height))]
            if let bytes=try? JSONSerialization.data(withJSONObject:value),let payload=String(data:bytes,encoding:.utf8) {
                next=clock+1/(pressure ? 12:24.0)
                pending=true;request+=1
                web.evaluateJavaScript("window.relayFrame("+payload+")"){[weak self] _,error in
                    self?.pending=false
                    if error != nil {self?.failed=true}
                }
            }
        }
        return painted==id
    }
}
