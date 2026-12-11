import SwiftUI
import WebKit

/// Native WKWebView bridge for Yadea's Aliyun slider captcha (`captcha/yadea.html`).
struct CaptchaWebView: UIViewRepresentable {
    let onVerifyParam: (String, @escaping (Bool) -> Void) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onVerifyParam: onVerifyParam)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "getVerifyResult")

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.isScrollEnabled = false
        context.coordinator.webView = webView

        if let url = Bundle.main.url(forResource: "yadea", withExtension: "html", subdirectory: "captcha")
            ?? Bundle.main.url(forResource: "yadea", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.loadHTMLString(Self.fallbackHTML, baseURL: URL(string: "https://o.alicdn.com"))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onVerifyParam: (String, @escaping (Bool) -> Void) -> Void
        weak var webView: WKWebView?

        init(onVerifyParam: @escaping (String, @escaping (Bool) -> Void) -> Void) {
            self.onVerifyParam = onVerifyParam
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "getVerifyResult",
                  let bodyString = message.body as? String,
                  let data = bodyString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let verifyParam = json["data"] as? String,
                  let callback = json["callback"] as? String else {
                return
            }

            onVerifyParam(verifyParam) { [weak self] accepted in
                DispatchQueue.main.async {
                    let js = "if (typeof window['\(callback)'] === 'function') { window['\(callback)'](\(accepted ? "true" : "false")); }"
                    self?.webView?.evaluateJavaScript(js, completionHandler: nil)
                }
            }
        }
    }

    private static let fallbackHTML = """
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <title>安全验证</title>
      <style>
        *{box-sizing:border-box}body{margin:0;padding:12px;background:transparent;color:#24374b;font:16px -apple-system,sans-serif}
        #captcha-element{position:relative;left:50%;width:320px;margin:12px 0;transform:translateX(-50%) scale(var(--captcha-scale,1));transform-origin:top center}
        #status{text-align:center;line-height:1.6}
      </style>
      <script src="https://o.alicdn.com/captcha-frontend/aliyunCaptcha/AliyunCaptcha.js"></script>
    </head>
    <body>
      <div id="captcha-element"></div><div id="button"></div><p id="status"></p>
      <script>
        function fitCaptcha(){document.documentElement.style.setProperty('--captcha-scale',Math.min(1,(window.innerWidth-24)/320));}
        fitCaptcha();window.addEventListener('resize',fitCaptcha);
        async function verify(parameter){
          return new Promise(resolve=>{
            const name='cb_'+Math.random().toString(36).slice(2);
            let finished=false;
            const timeout=setTimeout(()=>finish(false),30000);
            function finish(value){
              if(finished)return;
              finished=true;clearTimeout(timeout);delete window[name];
              resolve({captchaResult:value===true,bizResult:value===true});
            }
            window[name]=finish;
            try{window.webkit.messageHandlers.getVerifyResult.postMessage(JSON.stringify({data:parameter,callback:name}));}
            catch(error){finish(false);}
          });
        }
        if(typeof window.initAliyunCaptcha==='function'){
          window.initAliyunCaptcha({
            SceneId:'107xx9ir',prefix:'1ig3tb',mode:'embed',immediate:true,
            element:'#captcha-element',button:'#button',captchaVerifyCallback:verify,
            onBizResultCallback:function(){},slideStyle:{width:320,height:40},language:'cn'
          });
        }else{document.getElementById('status').textContent='无法加载验证服务，请检查网络后重试。';}
      </script>
    </body>
    </html>
    """
}
