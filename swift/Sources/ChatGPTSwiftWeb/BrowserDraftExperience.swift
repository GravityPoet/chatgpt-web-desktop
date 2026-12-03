import AppKit
import ChatGPTSwiftWebCore
import WebKit

extension BrowserWindowController {
    func refreshDraftDiagnostics() {
        guard !isDisposing, Self.canInjectPromptContent(into: webView.url) else { return }
        // Inspect capture availability only; never include the draft or other page content.
        webView.evaluateJavaScript(#"""
        (() => {
          const e=document.querySelector('[contenteditable="true"][aria-label*="Work" i],[role="textbox"][contenteditable="true"]');
          const b=[...document.querySelectorAll('button')].find(n=>/模型|model/i.test(n.getAttribute('aria-label') || '') && n.offsetWidth>0);
          const key=n => n.tagName+'.'+(n.getAttribute('class') || '').slice(0,370);
          const rect=n=>Array.from(['x','y','width','height'],k=>Math.round(n.getBoundingClientRect()[k]));
          const data=n=>{
            const s=getComputedStyle(n), props=['display','visibility','opacity','content-visibility','contain','container-type','position','z-index','position-visibility','position-anchor','overflow','clip','clip-path','mask-image','mask-size','filter','backdrop-filter','transform','scale','translate','perspective','backface-visibility','animation-name','animation-fill-mode','view-transition-name','will-change','isolation','mix-blend-mode','pointer-events'];
            return [key(n),rect(n),Object.fromEntries(props.map(p=>[p,s.getPropertyValue(p)]).filter(([p,v])=> v && !['auto','visible','none','1','normal','static','no-clip'].includes(v)))];
          };
          const ancestor=n=>{let list=[];for(;n;n=n.parentElement)list.push(data(n));return list};
          const hits=n=>{if(!n)return [];const r=n.getBoundingClientRect();return document.elementsFromPoint(r.x+r.width/2,r.y+r.height/2).slice(0,9).map(data)};
          return {paintReport:JSON.stringify({editor:ancestor(e),buttons:ancestor(b),hits:hits(b),editorHits:hits(e),
            animations:document.getAnimations().filter(a=>e&&a.effect?.target?.contains?.(e)).map(a=>[key(a.effect.target),a.animationName||'',a.playState,a.currentTime]),
            editorEmpty:e ? !e.textContent.trim():null}),
            ...window.__chatgptSwiftDraftUI?.diagnostics()};
        })()
        """#) { [weak self] result, error in
            guard let self, !self.isDisposing else { return }
            guard error == nil, let values = result as? [String: Any] else {
                self.draftCaptureDiagnostics = "页面捕获状态不可用"
                return
            }
            self.draftCaptureDiagnostics = values.keys.sorted().compactMap { key in
                guard let value=values[key], !(value is [Any]), !(value is [String:Any]) else { return nil }
                return "\(key)=\(value)"
            }.joined(separator: ", ")
        }
    }

    // The website switches mode without changing pathname or replacing the document.
    nonisolated static let temporaryChatPredicate = "new URLSearchParams(location.search).getAll('temporary-chat').includes('true')"

    nonisolated static func isTemporaryChat(_ url: URL?) -> Bool {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.queryItems?.contains { $0.name == "temporary-chat" && $0.value == "true" } == true
    }

    static func localPagePath(_ url: URL?) -> String? {
        guard let url, canInjectPromptContent(into: url), !isTemporaryChat(url) else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        return validDraftPath(path) ? path : nil
    }

    func draftKey(for path: String) -> String { (isQuickWindow ? "quick:" : "") + path }

    nonisolated static func validDraftPath(_ path: String) -> Bool {
        path.count <= 512 && path.hasPrefix("/") && !path.hasPrefix("//") &&
        path.range(of: #"^/[A-Za-z0-9_/-]*$"#, options: .regularExpression) != nil
    }

    func configureDraftExperience() {
        guard !isDisposing, Self.canInjectPromptContent(into: webView.url), ProfileStore.pendingDataMutation == nil else { return }
        let path = webView.url?.path.isEmpty == false ? webView.url!.path : "/"
        guard Self.validDraftPath(path) else { return }
        let options: [String: Any] = ["enabled": persistent && PromptDraftStore.isRestoreEnabled(), "path": path,
                                      "pageStateEnabled": persistent, "autofocus": (path == "/" || focusWhenReady) && window.isKeyWindow]
        guard let data = try? JSONSerialization.data(withJSONObject: options), let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__chatgptSwiftDraftUI?.configure(\(json));", completionHandler: nil)
    }

    func handlePromptDraftMessage(_ message: WKScriptMessage) {
        draftNativeMessageCount += 1
        guard persistent else { draftNativeDropReason = "临时窗口"; return }
        guard !isDisposing, ProfileStore.pendingDataMutation == nil,
              message.webView === webView, message.frameInfo.isMainFrame, Self.isTrustedChatGPTBridgeOrigin(message.frameInfo.securityOrigin),
              let payload = message.body as? [String: Any], let path = payload["path"] as? String,
              Self.validDraftPath(path), let action = payload["action"] as? String else { draftNativeDropReason = "来源或载荷"; return }
        if action == "ready" { configureDraftExperience(); draftNativeDropReason = "ready"; return }
        // Page events can save a draft, but cannot delete it. In particular, an empty composer
        // or an arriving reply is never interpreted as a request to clear the local copy.
        guard action == "save" else { draftNativeDropReason = "未知动作"; return }
        guard Self.localPagePath(webView.url) == path else { draftNativeDropReason = "临时聊天或页面已切换"; return }
        guard PromptDraftStore.isRestoreEnabled(),
              let text = payload["text"] as? String, text.count <= 200_000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { draftNativeDropReason = "空输入或超限"; return }
        PromptDraftStore.saveDraft(text, profileID: profileID, conversationID: draftKey(for: path))
        draftNativeSaveCount += 1
        draftNativeDropReason = "save"
    }

    @objc func restoreSavedDraft(_ sender: Any?) {
        guard persistent, !isDisposing, ProfileStore.pendingDataMutation == nil,
              Self.canInjectPromptContent(into: webView.url) else { return }
        if Self.isTemporaryChat(webView.url) { showToast("临时聊天不保存或恢复本机草稿"); return }
        guard let path = Self.localPagePath(webView.url) else { return }
        let text = PromptDraftStore.draft(for: profileID, conversationID: draftKey(for: path))
        guard !text.isEmpty else { showToast("本页没有可恢复的本机草稿"); return }
        restoreDraft(text, path: path)
    }

    private func restoreDraft(_ text: String, path: String) {
        guard Self.localPagePath(webView.url) == path, !isDisposing else { return }
        let literal = String(data: (try? JSONEncoder().encode(path)) ?? Data(), encoding: .utf8) ?? "\"\""
        let script = "location.pathname === \(literal) ? \(Self.restorePromptDraftScript(text: text)) : ({restored:false, reason:'page changed'})"
        webView.evaluateJavaScript(script) { [weak self] result, error in
            guard let self, !self.isDisposing, Self.localPagePath(self.webView.url) == path else { return }
            if let report = result as? [String: Any], report["restored"] as? Bool == true {
                PromptDraftStore.saveDraft(text, profileID: self.profileID, conversationID: self.draftKey(for: path))
                self.configureDraftExperience()
                return
            }
            let reason = (result as? [String: Any])?["reason"] as? String
            let detail = reason == "composer not empty" ? "输入框已有内容，保留现有输入；本机草稿仍在" : "页面或输入框尚未就绪，本机草稿仍在"
            self.showToast("恢复未完成：\(detail)", actionTitle: "重试", action: { [weak self] in self?.restoreDraft(text, path: path) }, duration: 12)
            if error != nil { browserLogger.debug("Draft restore script unavailable") }
        }
    }

    static let promptDraftCaptureScript = #"""
    (() => {
      const host = location.hostname.toLowerCase();
      const trusted = location.protocol === 'https:' && (host === 'chatgpt.com' || host.endsWith('.chatgpt.com') || host === 'chat.openai.com' || host.endsWith('.chat.openai.com'));
      const blocked = () => location.pathname.startsWith('/cdn-cgi/') || !!document.querySelector('iframe[src*="challenges.cloudflare.com"],.cf-turnstile,#cf-challenge-running,#challenge-stage,[data-cf-challenge]');
      if (!trusted || blocked() || window.__chatgptSwiftPromptDraftBridgeInstalled) return;
      window.__chatgptSwiftPromptDraftBridgeInstalled = true;
      const selector = '#prompt-textarea,textarea[data-testid="prompt-textarea"],[contenteditable="true"][data-testid="prompt-textarea"],[role="textbox"][contenteditable="true"]';
      const temporaryChat = () => \#(temporaryChatPredicate);
      // A SPA can reuse the same nonempty editor when the mode changes. Remember the
      // element, not its contents; don't snapshot it until an ordinary input event.
      const temporaryEditors = new WeakSet();
      let composer = null, state = { enabled:window.__chatgptSwiftDraftEnabled !== false, pageStateEnabled:window.__chatgptSwiftPersistent !== false, path:location.pathname, temporary:temporaryChat() };
      let pendingInput = null, timer = 0, composing = false, bootstrap = null;
      const textOf = element => {
        if (!element) return '';
        if (element instanceof HTMLTextAreaElement || element instanceof HTMLInputElement) return element.value || '';
        // Keep newlines without innerText's synchronous layout flush.
        const read = node => {
          if (node.nodeType === Node.TEXT_NODE) return node.nodeValue || '';
          if (!(node instanceof Element)) return '';
          if (node.tagName === 'BR') return '\n';
          let result = Array.from(node.childNodes, read).join('');
          if (/^(P|DIV|LI|PRE)$/.test(node.tagName) && node !== element) result += '\n';
          return result;
        };
        return read(element).replace(/\n$/, '');
      };
      const workModeActive = () => {
        if (composer && /(?:工作|work)/i.test(String(composer.getAttribute('aria-label') || ''))) return true;
        return Array.from(document.querySelectorAll('button,[role="button"],[role="tab"],[role="switch"]')).some(element => {
        const label = String(element.getAttribute('aria-label') || element.textContent || '').trim();
        if (!/^(工作|Work)$/i.test(label)) return false;
        return element.getAttribute('aria-pressed') === 'true' || element.getAttribute('aria-selected') === 'true' ||
          element.getAttribute('aria-checked') === 'true' || element.getAttribute('data-state') === 'on' || element.classList.contains('active');
        });
      };
      const post = payload => { if (blocked()) return; try { window.webkit.messageHandlers.promptDraft.postMessage(payload); } catch (_) {} };
      const currentComposer = () => composer?.isConnected ? composer : document.getElementById('prompt-textarea') || document.querySelector(selector);
      const focusIfIdle = () => {
        if (state.autofocus && !temporaryChat() && !workModeActive() && composer && (!document.activeElement || document.activeElement === document.body)) composer.focus({preventScroll:true});
      };
      const attach = () => {
        const next = document.getElementById('prompt-textarea') || document.querySelector(selector);
        if (next && temporaryChat()) temporaryEditors.add(next);
        if (!next || next === composer) return;
        composer = next;
        bootstrap?.disconnect();
        focusIfIdle();
        post({action:'ready',path:location.pathname});
      };
      const clearInput = () => {clearTimeout(timer);timer=0;pendingInput=null;};
      const flush = () => {
        clearTimeout(timer); timer = 0;
        if (!state.enabled || temporaryChat() || blocked()) { pendingInput = null; return; }
        if (composing || !pendingInput) return;
        const input = pendingInput; pendingInput = null;
        if (input.path !== location.pathname || temporaryEditors.has(input.element)) return;
        const text = textOf(input.element);
        if (!text.trim() || text.length > 200000) return;
        post({action:'save',text,path:input.path});
      };
      const onInput = event => {
        const target = event.target instanceof Element ? event.target.closest(selector) : null;
        if (!target) return;
        if (temporaryChat()) { temporaryEditors.add(target); clearInput(); return; }
        if (!state.enabled || composing || event.isComposing) return;
        temporaryEditors.delete(target);
        composer = target;
        pendingInput = {element:target,path:location.pathname};
        clearTimeout(timer); timer = setTimeout(flush, 350);
      };
      document.addEventListener('input',onInput,true);
      document.addEventListener('change',onInput,true);
      document.addEventListener('compositionstart',event => {if (event.target instanceof Element && event.target.closest(selector)) composing=true;},true);
      document.addEventListener('compositionend',event => {composing=false;onInput(event);},true);
      document.addEventListener('keydown',event => {
        if (event.isComposing || composing) return;
        if (event.key === 'Enter' && !event.shiftKey || (event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'r') flush();
      },true);
      document.addEventListener('submit',flush,true);
      document.addEventListener('click',event => {
        if (event.target instanceof Element && event.target.closest('a[href],[data-testid="send-button"],button[type="submit"]')) flush();
      },true);
      window.addEventListener('pagehide',flush);
      window.addEventListener('popstate',flush);
      document.addEventListener('visibilitychange',() => {if (document.hidden) flush();});
      document.addEventListener('focusin',event => {if (event.target instanceof Element && event.target.closest(selector)) attach();});
      let scrollTarget=document.scrollingElement, scrollTimer=0, main=document.querySelector('main');
      const pageState=() => {
        if (!state.pageStateEnabled || temporaryChat() || !scrollTarget || blocked()) return;
        const trail=[]; let target=scrollTarget;
        if (target !== document.scrollingElement) {
          while(target && target !== document.body && trail.length<24) {
            const parent=target.parentElement; if(!parent) return;
            trail.unshift(Array.prototype.indexOf.call(parent.children,target)); target=parent;
          }
        }
        const result={path:location.pathname,scrollTop:scrollTarget.scrollTop,trail};
        try {window.webkit.messageHandlers.pageState.postMessage(result);} catch(_) {}
        return result;
      };
      document.addEventListener('scroll',event => {
        if (temporaryChat()) return;
        const target=event.target===document ? document.scrollingElement : event.target;
        if (!main?.isConnected) main=document.querySelector('main');
        if (!(target instanceof Element) || main && !main.contains(target) && !target.contains(main)) return;
        const editor=currentComposer();
        if (editor && (editor.contains(target) || target.closest('form')?.contains(editor))) return;
        scrollTarget=target; clearTimeout(scrollTimer); scrollTimer=setTimeout(pageState,350);
      },{capture:true,passive:true});
      window.addEventListener('pagehide',pageState);
      window.__chatgptSwiftDraftUI={
        diagnostics:() => ({enabled:state.enabled && !temporaryChat(),composing,attached:!!composer?.isConnected,blocked:blocked(),workMode:workModeActive()}),
        configure:options => {
          if(options.path!==location.pathname) return;
          const temporary=temporaryChat();
          if(temporary || state.path!==options.path || state.temporary!==temporary) {
            clearInput(); clearTimeout(scrollTimer); scrollTarget=document.scrollingElement;
          }
          if (!options.enabled) clearInput();
          state={...options,temporary}; attach(); focusIfIdle();
        },
        snapshot:() => {
          const editor=currentComposer();
          if (temporaryChat()) { if (editor) temporaryEditors.add(editor); return null; }
          if (temporaryEditors.has(editor) && (editor.value || editor.textContent)) return null;
          return {path:location.pathname,text:textOf(editor)};
        },
        clear:clearInput,
        flush,pageState
      };
      attach();
      if(!composer) {
        let scheduled=false;
        bootstrap=new MutationObserver(() => {
          if(scheduled) return;scheduled=true;
          setTimeout(() => {scheduled=false;attach();},150);
        });
        bootstrap.observe(document.documentElement,{childList:true,subtree:true});
        setTimeout(() => bootstrap?.disconnect(),10000);
      }
    })()
    """#
}
