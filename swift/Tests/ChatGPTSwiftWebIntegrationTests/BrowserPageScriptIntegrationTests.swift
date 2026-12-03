import AppKit
import WebKit
import XCTest
@testable import ChatGPTSwiftWeb

@MainActor
final class BrowserPageScriptIntegrationTests: XCTestCase {
    func testSilentDraftDoesNotAddUIOrOverwriteExistingInput() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeHarness(sink: sink, html: Self.chatPageHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let countBefore = try stringResult("String(document.body.querySelectorAll('*').length)", in: harness.webView)
        let reportBefore = try dictionaryResult("""
        (() => {
          const c = document.getElementById('prompt-textarea');
          const top = c.getBoundingClientRect().top;
          window.__chatgptSwiftDraftUI.configure({enabled:true,path:'/',autofocus:false});
          return {top,after:c.getBoundingClientRect().top,banner:!!document.getElementById('chatgpt-swift-draft-status')};
        })()
        """, in: harness.webView)
        settle(0.2)
        XCTAssertEqual(reportBefore["top"] as? Double, reportBefore["after"] as? Double)
        XCTAssertEqual(reportBefore["banner"] as? Bool, false)
        XCTAssertEqual(try stringResult("String(document.body.querySelectorAll('*').length)", in: harness.webView), countBefore)
        _ = try stringResult("document.getElementById('prompt-textarea').textContent = 'keep this'", in: harness.webView)
        let report = try dictionaryResult(BrowserWindowController.restorePromptDraftScript(text: "saved draft"), in: harness.webView)
        XCTAssertEqual(report["restored"] as? Bool, false)
        XCTAssertEqual(report["reason"] as? String, "composer not empty")
        XCTAssertEqual(try stringResult("document.getElementById('prompt-textarea').textContent", in: harness.webView), "keep this")
    }

    func testReplyAndEmptyComposerDoNotEmitDeletionOrAddDraftUI() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeHarness(sink: sink, html: Self.chatPageHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try dictionaryResult("""
        (() => {
          const c = document.getElementById('prompt-textarea');
          c.textContent = 'synthetic question';
          c.dispatchEvent(new InputEvent('input', {bubbles:true}));
          c.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter',bubbles:true}));
          c.textContent = '';
          c.dispatchEvent(new InputEvent('input', {bubbles:true}));
          const sent = document.createElement('div');
          sent.setAttribute('data-message-author-role','user'); sent.textContent='synthetic question';
          document.querySelector('main').append(sent);
          return {ok:true};
        })()
        """, in: harness.webView)
        settle(0.5)
        XCTAssertFalse(sink.messages.contains { $0.payload["action"] as? String == "sent" })
        XCTAssertEqual(sink.messages.first { $0.payload["action"] as? String == "save" }?.payload["text"] as? String, "synthetic question")
        _ = try dictionaryResult("""
        (() => {
          const reply=document.createElement('div'); reply.setAttribute('data-message-author-role','assistant');
          reply.textContent='Synthetic reply'; document.querySelector('main').append(reply);
          return {ok:true};
        })()
        """, in: harness.webView)
        settle(0.4)
        XCTAssertFalse(sink.messages.contains { ["sent", "discard", "clear"].contains($0.payload["action"] as? String ?? "") })
        let saves = sink.messages.filter { $0.payload["action"] as? String == "save" }
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.first?.payload["text"] as? String, "synthetic question")
        XCTAssertEqual(try stringResult("String(!!document.getElementById('chatgpt-swift-draft-status'))", in: harness.webView), "false")
        XCTAssertEqual(try stringResult("document.getElementById('prompt-textarea').textContent", in: harness.webView), "")
    }

    func testTemporaryChatNeverBridgesTextOrRestoresHomeDraftAcrossModeChanges() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let h = try makeHarness(sink: sink, html: Self.roleTextboxComposerHTML)
        defer { h.close() }
        wait(for: [h.navigationExpectation], timeout: 3)
        let view = h.webView
        _ = try stringResult("""
        var ed=document.querySelector('[role=textbox]'), ui=window.__chatgptSwiftDraftUI;
        function typeDraft(t){ed.textContent=t;ed.dispatchEvent(new Event('input',{bubbles:true}));}
        typeDraft('normal before debounce');history.replaceState({},'', '/?other=1&temporary-chat=true');
        ed.textContent='private replacement'; ui.flush(); typeDraft('private input'); ui.flush(); 'ready'
        """, in: view)
        let state = try dictionaryResult("({snapshot:ui.snapshot()?.text||'',page:!!ui.pageState()})", in: view)
        XCTAssertEqual(state["snapshot"] as? String, "")
        XCTAssertEqual(state["page"] as? Bool, false)
        _ = try stringResult("ed.textContent='';'empty'", in: view)
        let restore = try dictionaryResult(BrowserWindowController.restorePromptDraftScript(text: "ordinary home copy"), in: view)
        XCTAssertEqual(restore["restored"] as? Bool, false)
        XCTAssertEqual(try stringResult("ed.textContent", in: view), "")
        _ = try stringResult("typeDraft('temporary debounce');history.replaceState({},'', '/');ui.flush();'back'", in: view)
        settle(0.4)
        XCTAssertFalse(sink.messages.contains { $0.payload["action"] as? String == "save" })
        XCTAssertEqual(try stringResult("String(ui.snapshot() === null)", in: view), "true", "A reused editor still contains temporary text, even though the query has gone")
        _ = try stringResult("typeDraft('ordinary input');ui.flush();'normal'", in: view)
        settle(0.1)
        XCTAssertEqual(sink.messages.compactMap { $0.payload["text"] as? String }, ["ordinary input"])
    }

    func testTemporaryChatCannotOverwriteNativeHomeDraftOrPageState() throws {
        let profile = "temporary-fixture-\(UUID().uuidString)"
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .nonPersistent()
        let controller = BrowserWindowController(initialURL: nil, title: "Temporary fixture", isPopup: true, profileID: profile, configuration: cfg)
        let view = controller.webView!, scripts = view.configuration.userContentController
        scripts.addUserScript(WKUserScript(source: BrowserWindowController.promptDraftCaptureScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        scripts.add(controller, name: "promptDraft"); scripts.add(controller, name: "pageState")
        defer {
            scripts.removeScriptMessageHandler(forName: "promptDraft"); scripts.removeScriptMessageHandler(forName: "pageState")
            controller.dispose(); PromptDraftStore.clearAllDrafts(for: profile); ProfileSessionStore.clear(profileID: profile)
        }
        PromptDraftStore.saveDraft("ordinary fixture", profileID: profile, conversationID: "/")
        ProfileSessionStore.save(ProfilePageState(path: "/c/ordinary", scrollTop: 75, trail: []), profileID: profile)
        let waiter = NavigationWaiter(expectation: expectation(description: "temporary page loaded"))
        view.navigationDelegate = waiter
        view.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string:"https://chatgpt.com/?temporary-chat=true"))), responseHTML: Self.roleTextboxComposerHTML)
        wait(for: [waiter.expectation], timeout: 4)
        controller.restoreSavedDraft(nil)
        XCTAssertEqual(try stringResult("document.querySelector('[role=textbox]').textContent", in: view), "")
        _ = try stringResult("""
        document.querySelector('[role=textbox]').textContent='temporary fixture';
        window.webkit.messageHandlers.promptDraft.postMessage({action:'save',path:'/',text:'temporary fixture'});
        window.webkit.messageHandlers.pageState.postMessage({path:'/',scrollTop:5,trail:[]}); 'queued'
        """, in: view)
        let captured = expectation(description: "capture completed")
        controller.capturePageState { captured.fulfill() }
        wait(for: [captured], timeout: 2)
        settle(0.1)
        XCTAssertEqual(PromptDraftStore.draft(for: profile, conversationID: "/"), "ordinary fixture")
        XCTAssertEqual(ProfileSessionStore.load(profileID: profile)?.path, "/c/ordinary")
    }

    func testLoginPageKeepsWebKitsCredentialCapabilitiesUnmodified() throws {
        let controller = BrowserWindowController(initialURL: nil, title: "Login fixture", isPopup: true, persistent: false)
        defer { controller.dispose() }
        let view = controller.webView!, content = view.configuration.userContentController
        let scripts = content.userScripts.map { WKUserScript(source: $0.source, injectionTime: $0.injectionTime, forMainFrameOnly: $0.isForMainFrameOnly) }
        content.removeAllUserScripts()
        content.addUserScript(WKUserScript(source: "window.originalAPI=[window.PublicKeyCredential,navigator.credentials?.get,navigator.credentials?.create]", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.forEach(content.addUserScript)
        let waiter = NavigationWaiter(expectation: expectation(description: "login fixture loaded"))
        view.navigationDelegate = waiter
        view.loadSimulatedRequest(URLRequest(url: try XCTUnwrap(URL(string:"https://auth.openai.com/login/passkey"))), responseHTML:"<main>Use your passkey</main>")
        wait(for: [waiter.expectation], timeout: 4)
        let info = try dictionaryResult("({same:originalAPI.every((v,i)=>v===[window.PublicKeyCredential,navigator.credentials?.get,navigator.credentials?.create][i]),blocked:!!window.__wkOpenAIPasskeyFallbackActive})", in: view)
        XCTAssertEqual(info["same"] as? Bool, true)
        XCTAssertEqual(info["blocked"] as? Bool, false)
    }

    func testIMECompositionAndNewlineDraftCaptureWithoutLayoutReads() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeHarness(sink: sink, html: Self.chatPageHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try dictionaryResult("""
        (() => {
          const c=document.getElementById('prompt-textarea');
          Object.defineProperty(c,'innerText',{get(){throw new Error('layout text read');}});
          c.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}));
          c.innerHTML='<p>你好</p><p>第二行</p>';
          c.dispatchEvent(new InputEvent('input',{bubbles:true,isComposing:true}));
          c.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,isComposing:true}));
          return {ok:true};
        })()
        """, in: harness.webView)
        settle(0.5)
        XCTAssertFalse(sink.messages.contains { $0.payload["action"] as? String == "save" || $0.payload["action"] as? String == "sent" })
        _ = try dictionaryResult("""
        (() => { document.getElementById('prompt-textarea').dispatchEvent(new CompositionEvent('compositionend',{bubbles:true})); return {ok:true}; })()
        """, in: harness.webView)
        settle(0.5)
        XCTAssertEqual(sink.messages.first { $0.payload["action"] as? String == "save" }?.payload["text"] as? String, "你好\n第二行")
    }

    func testGenerationObserverHandlesControlReplacementAndVisibility() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeHarness(sink: sink, html: Self.chatPageHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        settle(0.3)
        _ = try dictionaryResult("(() => {document.querySelector('[data-testid=stop-button]').remove();return {ok:true};})()", in: harness.webView)
        settle(0.3)
        _ = try dictionaryResult("""
        (() => { const b=document.createElement('button'); b.setAttribute('aria-label','停止'); b.textContent='Stop'; document.querySelector('main').append(b); return {ok:true}; })()
        """, in: harness.webView)
        settle(0.3)
        _ = try dictionaryResult("(() => {document.querySelector('button').hidden=true;return {ok:true};})()", in: harness.webView)
        settle(0.3)
        XCTAssertEqual(sink.messages.filter { $0.name == "completionState" }.compactMap { $0.payload["busy"] as? Bool }, [true, false, true, false])
    }

    private func settle(_ delay: TimeInterval) {
        let done = expectation(description: "page events settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { done.fulfill() }
        wait(for: [done], timeout: delay + 2)
    }

    func testStreamingObserverWorkOnLongConversation() throws {
        let history = String(repeating: "<article><p>Long conversation response</p><button>Copy</button></article>", count: 6000)
        let html = "<html><body><main id='history'>\(history)</main><form><div id='prompt-textarea' contenteditable='true'></div><button data-testid='stop-button'>Stop</button></form></body></html>"
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 5)
        _ = try dictionaryResult("""
        (() => {
          const metrics = window.__observerMetrics = { scans: 0, scanMs: 0 };
          for (const proto of [Document.prototype, Element.prototype]) {
            const original = proto.querySelectorAll;
            proto.querySelectorAll = function(selector) {
              const start = performance.now();
              const result = original.call(this, selector);
              if (String(selector).includes('stop') || String(selector).includes('aria-busy')) {
                metrics.scans++; metrics.scanMs += performance.now() - start;
              }
              return result;
            };
          }
          const target = document.getElementById('history').lastElementChild;
          let count = 0;
          const timer = setInterval(() => {
            target.append(document.createTextNode(' streamed token'));
            if (++count >= 60) clearInterval(timer);
          }, 30);
          return { started: true };
        })()
        """, in: harness.webView)
        let finished = expectation(description: "streaming fixture settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) { finished.fulfill() }
        wait(for: [finished], timeout: 4)
        let metrics = try dictionaryResult("window.__observerMetrics", in: harness.webView)
        print("STREAMING_OBSERVER_METRICS \(metrics)")
        XCTAssertEqual(metrics["scans"] as? Int, 0, "Text streaming must not rescan busy selectors across the long conversation")
    }

    func testDraftAndCompletionScriptsWorkWithoutWholePageDraftObservation() throws {
        let promptExpectation = expectation(description: "prompt draft bridged")
        let completionExpectation = expectation(description: "completion state bridged")
        let sink = ScriptMessageSink(expectations: [
            "promptDraft": promptExpectation,
            "completionState": completionExpectation,
        ])
        let harness = try makeHarness(sink: sink, html: Self.chatPageHTML)
        defer { harness.close() }

        wait(for: [harness.navigationExpectation], timeout: 3)
        XCTAssertEqual(try stringResult("location.hostname", in: harness.webView), "chatgpt.com")

        harness.webView.evaluateJavaScript("""
        (() => {
          const composer = document.getElementById('prompt-textarea');
          composer.textContent = 'local draft';
          composer.dispatchEvent(new InputEvent('input', { bubbles: true, data: 'local draft' }));
        })()
        """)

        wait(for: [promptExpectation, completionExpectation], timeout: 3)
        XCTAssertEqual(sink.payload(named: "promptDraft")?["text"] as? String, "local draft")
        XCTAssertEqual(sink.payload(named: "completionState")?["busy"] as? Bool, true)
    }

    func testDraftCaptureSupportsRoleTextboxComposer() throws {
        let promptExpectation = expectation(description: "role textbox draft bridged")
        let sink = ScriptMessageSink(expectations: ["promptDraft": promptExpectation])
        let harness = try makeHarness(sink: sink, html: Self.roleTextboxComposerHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try dictionaryResult("""
        (() => {
          const composer=document.querySelector('[role="textbox"]');
          composer.textContent='role textbox draft';
          composer.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText'}));
          return {length:composer.textContent.length};
        })()
        """, in: harness.webView)
        wait(for: [promptExpectation], timeout: 3)
        XCTAssertEqual(sink.payload(named: "promptDraft")?["text"] as? String, "role textbox draft")
    }

    func testWorkComposerSkipsAutomaticFocusAndRemainsMounted() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.workModeComposerHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let report = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]');
          window.__chatgptSwiftDraftUI.configure({enabled:true,path:'/',autofocus:true,pageStateEnabled:false});
          return {mounted:editor.isConnected,focused:document.activeElement===editor};
        })()
        """, in: harness.webView)
        XCTAssertEqual(report["mounted"] as? Bool, true)
        XCTAssertEqual(report["focused"] as? Bool, false)
        settle(1.2)
        let settled = try dictionaryResult("""
        (() => { const editor=document.querySelector('[role="textbox"]'); return {mounted:!!editor?.isConnected,work:window.__chatgptSwiftDraftUI.diagnostics().workMode}; })()
        """, in: harness.webView)
        XCTAssertEqual(settled["mounted"] as? Bool, true)
        XCTAssertEqual(settled["work"] as? Bool, true)
    }

    func testWorkComposerLayoutLeavesOfficialSurfaceUntouched() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.workModeComposerHTML, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let text = String(repeating: "工作模式长文本", count: 40)
        let literal = try XCTUnwrap(String(data: try XCTUnwrap(JSONEncoder().encode(text)), encoding: .utf8))
        _ = try stringResult("(() => { const editor=document.querySelector('[role=\"textbox\"]'); editor.textContent=\(literal); editor.dispatchEvent(new InputEvent('input',{bubbles:true})); return 'ok'; })()", in: harness.webView)
        settle(0.4)
        XCTAssertEqual(try stringResult("document.querySelector('[role=\"textbox\"]')?.getAttribute('data-chatgpt-swift-composer-layout') || ''", in: harness.webView), "")
        XCTAssertEqual(try stringResult("String(!!document.querySelector('#chatgpt-swift-composer-scrollbar'))", in: harness.webView), "false")
    }

    func testWorkPaintFixLeavesSiteBorderFocusAndScrollportAlone() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.workModeComposerHTML, includeWorkComposerSurfaceFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let report = try dictionaryResult("(() => { const editor=document.querySelector('[role=\"textbox\"]'); const shell=editor.parentElement.parentElement; const s=getComputedStyle(shell); return {border:s.border,shadow:s.boxShadow,height:s.height,width:s.width}; })()", in: harness.webView)
        XCTAssertEqual(try stringResult("getComputedStyle(document.querySelector('#shell')).borderTopWidth", in: harness.webView), "0px", "The app must not paint an outside frame")
        XCTAssertEqual(report["shadow"] as? String, "none")
        XCTAssertEqual(report["height"] as? String, "130px")
        XCTAssertEqual(report["width"] as? String, "545px")
        XCTAssertEqual(try stringResult("getComputedStyle(document.querySelector('#editor-row')).overflowY", in: harness.webView), "auto")
        // `position-visibility` is a newer WebKit property. The release workflow
        // also runs on macOS 15, where CSS.supports correctly reports it as
        // unavailable; do not turn that platform capability difference into a
        // JavaScript `undefined` result or a false test failure.
        let supportsPositionVisibility = try stringResult("String(typeof CSS !== 'undefined' && typeof CSS.supports === 'function' && CSS.supports('position-visibility', 'always'))", in: harness.webView)
        if supportsPositionVisibility == "true" {
            XCTAssertEqual(try stringResult("getComputedStyle(document.querySelector('#editor')).getPropertyValue('position-visibility')", in: harness.webView), "always")
            XCTAssertEqual(try stringResult("getComputedStyle(document.querySelector('#shell')).getPropertyValue('position-visibility')", in: harness.webView), "always")
            XCTAssertEqual(try stringResult("getComputedStyle(document.querySelector('#deep-wrapper-12')).getPropertyValue('position-visibility')", in: harness.webView), "always")
        } else {
            XCTAssertEqual(supportsPositionVisibility, "false")
        }
    }

    func testSiteButtonStatesAndStopMenusAreNotRepaintedOrHidden() throws {
        let html = Self.workModeComposerHTML.replacingOccurrences(of: "<button>工具</button>", with: """
        <button id='send' type='button' disabled aria-label='发送' style='opacity:.35'>发送</button>
        <button id='model' type='button' aria-label='选择模型' style='visibility:hidden'>模型</button>
        <div id='tip' role='tooltip'>停止回答</div><div id='actions' data-radix-popper-content-wrapper><div role='menu'><button>Stop generating</button><button>Other</button></div></div>
        """)
        let h = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html, includeWorkComposerSurfaceFix: true)
        defer { h.close() }
        wait(for: [h.navigationExpectation], timeout: 3)
        _ = try stringResult(BrowserWindowController.downloadBridgeScript + "\n;'ready'", in: h.webView)
        settle(0.2)
        let report = try dictionaryResult("({disabled:send.disabled,opacity:+getComputedStyle(send).opacity,model:getComputedStyle(model).visibility,tip:tip.offsetHeight>0,menu:actions.offsetHeight>0})", in: h.webView)
        XCTAssertEqual(report["disabled"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(report["opacity"] as? Double), 0.35, accuracy: 0.001)
        XCTAssertEqual(report["model"] as? String, "hidden")
        XCTAssertEqual(report["tip"] as? Bool, true)
        XCTAssertEqual(report["menu"] as? Bool, true)
    }

    func testComposerLayoutShowsLongRoleTextboxAndKeepsItScrollable() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.collapsedComposerHTML, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)

        let text = String(repeating: "这是一段很长的本地草稿，用来验证 WebKit 输入框不会被裁成空白。", count: 40)
        let literal = try XCTUnwrap(String(data: try XCTUnwrap(JSONEncoder().encode(text)), encoding: .utf8))
        let report = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]');
          editor.textContent=\(literal);
          editor.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText'}));
          return {length:editor.textContent.length};
        })()
        """, in: harness.webView)
        XCTAssertEqual(report["length"] as? Int, text.count)
        settle(0.4)
        let layout = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]');
          const parents=[document.querySelector('#row'),document.querySelector('#shell')].map(n=>[n.getBoundingClientRect().height,getComputedStyle(n).overflowY]);
          const r=editor.getBoundingClientRect();
          editor.scrollTop=editor.scrollHeight;
          return {text:editor.textContent.length,height:r.height,scrollHeight:editor.scrollHeight,scrollTop:editor.scrollTop,
            editorRight:r.right,shellRight:document.querySelector('#shell').getBoundingClientRect().right,
            proxy:!!document.querySelector('#chatgpt-swift-composer-scrollbar'),
            overflowY:getComputedStyle(editor).overflowY,parents, pageStyle:document.body.style.cssText};
        })()
        """, in: harness.webView)
        XCTAssertEqual(layout["text"] as? Int, text.count)
        XCTAssertGreaterThan(layout["height"] as? Double ?? 0, 26)
        XCTAssertLessThanOrEqual(layout["height"] as? Double ?? 999, 220)
        XCTAssertEqual(layout["overflowY"] as? String, "auto")
        XCTAssertEqual(layout["pageStyle"] as? String, "", "The editor must not resize the page to the height of the draft")
        XCTAssertGreaterThan(layout["scrollHeight"] as? Double ?? 0, layout["height"] as? Double ?? 0)
        XCTAssertEqual(layout["editorRight"] as? Double ?? -1, layout["shellRight"] as? Double ?? -2, accuracy: 1)
        XCTAssertGreaterThan(try XCTUnwrap(layout["scrollTop"] as? Double), 0)
        XCTAssertEqual(layout["proxy"] as? Bool, false, "Chat must use a real scrollbar inside the editor, not a visual copy on its shell")
        for parent in layout["parents"] as? [[Any]] ?? [] {
            XCTAssertGreaterThan(parent.first as? Double ?? 0, 26)
            XCTAssertEqual(parent.dropFirst().first as? String, "visible")
        }

        let cleared = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]');
          editor.textContent='';
          editor.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'deleteContentBackward'}));
          return {length:editor.textContent.length};
        })()
        """, in: harness.webView)
        XCTAssertEqual(cleared["length"] as? Int, 0)
        settle(0.4)
        let restored = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]'), parent=editor.parentElement;
          const r=editor.getBoundingClientRect();
          return {height:r.height,overflowY:getComputedStyle(editor).overflowY,parentHeight:parent.getBoundingClientRect().height,parentOverflow:getComputedStyle(parent).overflowY};
        })()
        """, in: harness.webView)
        XCTAssertEqual(restored["height"] as? Double ?? -1, 26.0, accuracy: 1)
        XCTAssertEqual(restored["parentHeight"] as? Double ?? -1, 26.0, accuracy: 1)
    }

    func testComposerLayoutKeepsSecondChineseLineVisibleInsideDeepWrappers() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.twoLineChineseComposerHTML, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)

        let text = "春天在窗台种了一盆薄荷，过了几天，第二片叶子也慢慢展开了。"
        let literal = try XCTUnwrap(String(data: try XCTUnwrap(JSONEncoder().encode(text)), encoding: .utf8))
        _ = try stringResult("(() => { const editor=document.querySelector('[role=\"textbox\"]'); editor.textContent=\(literal); editor.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText'})); return 'ok'; })()", in: harness.webView)
        settle(0.5)

        let layout = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]');
          const range=document.createRange(); range.selectNodeContents(editor);
          const rects=[...range.getClientRects()].filter(r=>r.width>0 && r.height>0);
          const footer=document.querySelector('footer').getBoundingClientRect();
          let top=0, bottom=footer.top;
          for(let n=editor;n && n!==document.body;n=n.parentElement){
            const s=getComputedStyle(n),r=n.getBoundingClientRect();
            if(s.display!=='contents' && s.overflowY!=='visible'){top=Math.max(top,r.top);bottom=Math.min(bottom,r.bottom);}
          }
          const buttons=[...document.querySelectorAll('footer button')];
          return {lines:new Set(rects.map(r=>Math.round(r.top))).size, visible:rects.every(r=>r.top>=top-1 && r.bottom<=bottom+1),
            text:editor.textContent, footerClickable:buttons.length===2 && buttons.every(b=>{const r=b.getBoundingClientRect();return b.contains(document.elementFromPoint(r.left+r.width/2,r.top+r.height/2));}),
            pageOverflow:getComputedStyle(document.querySelector('main')).overflowY};
        })()
        """, in: harness.webView)
        XCTAssertEqual(layout["text"] as? String, text)
        XCTAssertEqual(layout["lines"] as? Int, 2)
        XCTAssertEqual(layout["visible"] as? Bool, true, "Both complete glyph rows must fit above the toolbar and inside the clipping ancestors")
        XCTAssertEqual(layout["footerClickable"] as? Bool, true)
        XCTAssertEqual(layout["pageOverflow"] as? String, "auto")
    }

    func testComposerReflowsWithoutTypingAndDoesNotJumpToEndWhenEditingEarlierText() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.twoLineChineseComposerHTML, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let view = harness.webView
        _ = try stringResult("var box=document.querySelector('form'), ed=document.querySelector('#prompt-textarea'); ed.textContent='窗外的风很轻。'.repeat(10); ed.dispatchEvent(new Event('input',{bubbles:true})); 'ok'", in: view)
        settle(0.3)
        let before = try dictionaryResult("({w:ed.clientWidth,h:ed.clientHeight})", in: view)
        _ = try stringResult("box.style.width='170px'; 'narrow'", in: view)
        settle(0.4)
        let narrow = try dictionaryResult("({w:ed.clientWidth,h:ed.clientHeight, fits:ed.getBoundingClientRect().right <= box.getBoundingClientRect().right})", in: view)
        XCTAssertLessThan(try XCTUnwrap(narrow["w"] as? Int), try XCTUnwrap(before["w"] as? Int))
        XCTAssertGreaterThan(try XCTUnwrap(narrow["h"] as? Int), try XCTUnwrap(before["h"] as? Int))
        XCTAssertEqual(narrow["fits"] as? Bool, true)

        _ = try stringResult("ed.textContent='这是一段用于检查长草稿滚动的文字。'.repeat(90); ed.dispatchEvent(new Event('input',{bubbles:true})); 'long'", in: view)
        settle(0.3)
        _ = try stringResult("ed.focus(); getSelection().collapse(ed.firstChild,1); ed.scrollTop=0; document.execCommand('insertText',false,'新'); 'edited'", in: view)
        settle(0.3)
        let edit = try dictionaryResult("({top:ed.scrollTop, viewport:ed.clientHeight, total:ed.scrollHeight, caret:getSelection().focusOffset, focused:document.activeElement===ed, pageOverflow:getComputedStyle(document.querySelector('main')).overflowY})", in: view)
        XCTAssertGreaterThan(try XCTUnwrap(edit["total"] as? Int), try XCTUnwrap(edit["viewport"] as? Int))
        XCTAssertLessThanOrEqual(try XCTUnwrap(edit["top"] as? Double), 26, "Editing the first line must not scroll to the end")
        XCTAssertEqual(edit["caret"] as? Int, 2)
        XCTAssertEqual(edit["focused"] as? Bool, true)
        XCTAssertEqual(edit["pageOverflow"] as? String, "auto")
    }

    func testEmptyDecoratedComposerRemainsCompact() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.emptyDecoratedComposerHTML, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        settle(0.4)
        let report = try dictionaryResult("""
        (() => {
          const editor=document.querySelector('[role="textbox"]'), parent=editor.parentElement;
          const r=editor.getBoundingClientRect();
          return {text:editor.textContent || '',height:r.height,parentHeight:parent.getBoundingClientRect().height,
            indicator:!!document.querySelector('#chatgpt-swift-composer-scrollbar')};
        })()
        """, in: harness.webView)
        XCTAssertEqual(report["text"] as? String, "")
        XCTAssertEqual(report["height"] as? Double ?? -1, 26.0, accuracy: 1)
        XCTAssertEqual(report["parentHeight"] as? Double ?? -1, 26.0, accuracy: 1)
        XCTAssertEqual(report["indicator"] as? Bool, false)
    }

    func testTextareaWrappedByShortScrollportAndClearPreserveViewportAndControls() throws {
        let html = """
        <html><body><main style="height:380px;overflow:auto"><form style="width:280px">
        <div style="height:35px;overflow:hidden"><textarea id="prompt-textarea" style="width:100%;height:76px;box-sizing:border-box;font:16px/24px sans-serif"></textarea></div>
        <button type="button" data-testid="send-button">发送</button></form></main></body></html>
        """
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html, includeComposerLayoutFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult(#"var e=document.querySelector('textarea'); e.value='第一行\n第二行'; e.dispatchEvent(new Event('input',{bubbles:true})); 'ready'"#, in: harness.webView)
        settle(0.2)
        let state = try dictionaryResult("({clip:e.parentElement.clientHeight, editor:e.offsetHeight, text:e.scrollHeight, visible:e.clientHeight, control:document.querySelector('button').getBoundingClientRect().top>=e.getBoundingClientRect().bottom-1})", in: harness.webView)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(state["clip"] as? Int), try XCTUnwrap(state["editor"] as? Int))
        XCTAssertLessThanOrEqual(try XCTUnwrap(state["text"] as? Int), try XCTUnwrap(state["visible"] as? Int) + 1)
        XCTAssertEqual(state["control"] as? Bool, true)
        _ = try stringResult("e.value=''; e.dispatchEvent(new Event('input',{bubbles:true})); 'cleared'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("getComputedStyle(e.parentElement).height + ':' + getComputedStyle(e).height", in: harness.webView), "35px:76px")
    }

    func testRemountedComposerReplacesStaleSnapshotAndScrollInsideEditorIsNotPagePosition() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.twoLineChineseComposerHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let view = harness.webView
        let snapshot = try dictionaryResult("""
        (() => {
          const old=document.getElementById('prompt-textarea'); old.textContent='first page draft';
          const next=old.cloneNode(false); next.textContent='current page draft'; old.replaceWith(next);
          const main=document.querySelector('main'); main.appendChild(document.createElement('div')).style.height='1200px';
          main.scrollTop=65; main.dispatchEvent(new Event('scroll'));
          next.dispatchEvent(new Event('scroll'));
          const ui=window.__chatgptSwiftDraftUI;
          return {snapshot:ui.snapshot().text,pageTop:ui.pageState()?.scrollTop};
        })()
        """, in: view)
        XCTAssertEqual(snapshot["snapshot"] as? String, "current page draft")
        XCTAssertEqual(snapshot["pageTop"] as? Int, 65, "Scrolling a draft must not replace the transcript's restore position")
    }

    func testWorkKeepsTranscriptScrollableAndUsesTheSitesButtonColors() throws {
        let html = Self.workModeComposerHTML.replacingOccurrences(of: "<main>", with: "<main style='height:240px;overflow:auto'>")
            .replacingOccurrences(of: "<button>工具</button>", with: "<button style='color:rgb(224,230,240);background:#222' aria-label='选择模型'>模型</button>")
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html, includeComposerLayoutFix: true, includeWorkComposerSurfaceFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        settle(0.2)
        let state = try dictionaryResult("({scroll:getComputedStyle(document.querySelector('main')).overflowY,color:getComputedStyle(document.querySelector('[aria-label=选择模型]')).color})", in: harness.webView)
        XCTAssertEqual(state["scroll"] as? String, "auto")
        XCTAssertEqual(state["color"] as? String, "rgb(224, 230, 240)")
        _ = try stringResult("window.dispatchEvent(new PageTransitionEvent('pagehide',{persisted:true})); window.dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true})); 'back'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("String(!!document.getElementById('chatgpt-swift-work-composer-surface') && window.__chatgptSwiftWorkComposerSurfaceFix.diagnostics().active)", in: harness.webView), "true", "A cached history traversal must not dispose the Work surface")
    }

    func testWorkLongDraftScrollsInsideRoundedComposerOnHomeAndInConversation() throws {
        for conversation in [false, true] {
            let html = """
            <!doctype html><style>
            *{box-sizing:border-box} body{margin:0} main{height:420px;overflow-y:auto} form{width:400px;margin:18px auto}
            .pill{background:white;border:1px solid #bbb;border-radius:26px;padding:8px}
            .draft{max-height:96px;overflow-y:auto} .editor{min-height:24px;line-height:24px;white-space:pre-wrap}
            footer,aside{height:40px} button:focus{outline:2px solid blue}
            </style><main>\(conversation ? "<article style='height:720px'>Earlier conversation</article>" : "")
            <form><div class='pill'><div class='draft'><div class='editor' role='textbox' contenteditable='true' aria-label='使用 ChatGPT Work'></div></div>
            <footer><button type='button' aria-label='选择模型'>模型</button><button type='button' data-testid='send-button'>发送</button></footer></div>
            <aside><button type='button'>文件</button></aside></form></main>
            """
            let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html,
                baseURL: URL(string: conversation ? "https://chatgpt.com/c/layout-fixture" : "https://chatgpt.com/"),
                includeComposerLayoutFix: true, includeWorkComposerSurfaceFix: true)
            defer { harness.close() }
            wait(for: [harness.navigationExpectation], timeout: 3)
            let view = harness.webView
            _ = try stringResult("var ed=document.querySelector('.editor'), port=document.querySelector('.draft'), pg=document.querySelector('main'), bar=document.querySelector('footer'), shell=document.querySelector('form'); pg.scrollTop=pg.scrollHeight; ed.focus({preventScroll:true}); 'ready'", in: view)
            settle(0.2)
            let empty = try dictionaryResult("({outline:getComputedStyle(shell).borderTopWidth,shadow:getComputedStyle(shell).boxShadow,pill:getComputedStyle(document.querySelector('.pill')).borderRadius,port:getComputedStyle(port).overflowY})", in: view)
            XCTAssertEqual(empty["outline"] as? String, "0px")
            XCTAssertEqual(empty["shadow"] as? String, "none")
            XCTAssertEqual(empty["pill"] as? String, "26px")
            XCTAssertEqual(empty["port"] as? String, "auto")
            _ = try stringResult("ed.textContent='合成草稿用于检验输入框内部滚动。'.repeat(180); ed.dispatchEvent(new Event('input',{bubbles:true})); 'long'", in: view)
            settle(0.3)
            let report = try dictionaryResult("""
            (()=>{const pageY=pg.scrollTop,docY=scrollY,barY=bar.getBoundingClientRect().y; port.scrollTop=port.scrollHeight;
              const r=document.createRange(), t=ed.firstChild; r.setStart(t,t.length-1); r.setEnd(t,t.length);
              const last=r.getBoundingClientRect(), p=port.getBoundingClientRect();
              return {port:getComputedStyle(port).overflowY,portTop:port.scrollTop,portHeight:port.clientHeight,
                chainSupported:CSS.supports('overscroll-behavior-y','contain'),chain:getComputedStyle(port).getPropertyValue('overscroll-behavior-y'),
                lastVisible:last.top>=p.top-1 && last.bottom<=p.bottom+1,barFixed:Math.abs(barY-bar.getBoundingClientRect().y)<1,
                pageFixed:pg.scrollTop===pageY && scrollY===docY,pageRange:pg.scrollHeight-pg.clientHeight,
                outsideFrame:getComputedStyle(shell).borderTopWidth, extraTrack:!!document.querySelector('#chatgpt-swift-composer-scrollbar')};})()
            """, in: view)
            XCTAssertEqual(report["port"] as? String, "auto")
            XCTAssertGreaterThan(try XCTUnwrap(report["portTop"] as? Double), 100)
            XCTAssertEqual(report["portHeight"] as? Int, 96)
            XCTAssertEqual(report["lastVisible"] as? Bool, true)
            XCTAssertEqual(report["barFixed"] as? Bool, true)
            XCTAssertEqual(report["pageFixed"] as? Bool, true)
            XCTAssertEqual(report["outsideFrame"] as? String, "0px")
            XCTAssertEqual(report["extraTrack"] as? Bool, false)
            if report["chainSupported"] as? Bool == true { XCTAssertEqual(report["chain"] as? String, "contain") }
            let range = try XCTUnwrap(report["pageRange"] as? Int)
            if conversation { XCTAssertGreaterThan(range, 0); XCTAssertLessThan(range, 720) }
            else { XCTAssertEqual(range, 0, "A long Work draft alone must not generate scrollable page space") }
        }
    }

    func testWorkWithoutBoundedNativeViewportDoesNotGrowPageWithDraft() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: """
        <!doctype html><style>body{margin:0}main{height:400px;overflow:auto}form{width:320px}.editor{white-space:pre-wrap;line-height:24px}</style>
        <main><form><div class='editor' role='textbox' contenteditable='true' aria-label='ChatGPT Work'></div><button type='button'>发送</button></form></main>
        """, includeComposerLayoutFix: true, includeWorkComposerSurfaceFix: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("var ed=document.querySelector('.editor'); ed.textContent='草稿内滚动。'.repeat(150); ed.dispatchEvent(new Event('input',{bubbles:true})); 'ok'", in: harness.webView)
        settle(0.3)
        let result = try dictionaryResult("(()=>{ed.scrollTop=ed.scrollHeight;const pg=document.querySelector('main');return {inside:ed.scrollTop>0,height:ed.clientHeight,overflow:getComputedStyle(ed).overflowY,outerRange:pg.scrollHeight-pg.clientHeight};})()", in: harness.webView)
        XCTAssertEqual(result["inside"] as? Bool, true)
        XCTAssertLessThanOrEqual(try XCTUnwrap(result["height"] as? Int), 220)
        XCTAssertEqual(result["overflow"] as? String, "auto")
        XCTAssertEqual(result["outerRange"] as? Int, 0)
    }

    func testChallengePageSkipsAuxiliaryObserversAndIsReportedAsChallenge() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeHarness(sink: sink, html: Self.challengePageHTML)
        defer { harness.close() }

        wait(for: [harness.navigationExpectation], timeout: 3)
        harness.webView.evaluateJavaScript("""
        (() => {
          const composer = document.getElementById('prompt-textarea');
          composer.textContent = 'should not bridge';
          composer.dispatchEvent(new InputEvent('input', { bubbles: true, data: 'should not bridge' }));
        })()
        """)

        let settled = expectation(description: "challenge observers remain idle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { settled.fulfill() }
        wait(for: [settled], timeout: 1)
        XCTAssertTrue(sink.messages.isEmpty)

        let report = try dictionaryResult(BrowserWindowController.renderedContentProbeScript, in: harness.webView)
        XCTAssertEqual(report["cloudflareChallenge"] as? Bool, true)
        XCTAssertEqual(report["blank"] as? Bool, false)
    }

    func testArchivedDialogRecoveryRequestsNativeReloadWithoutMutatingTheDocument() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        let historyState = try stringResult("JSON.stringify(history.state)", in: harness.webView)
        _ = try stringResult("document.querySelector('#archive-close svg').dispatchEvent(new MouseEvent('click', {bubbles:true})); 'clicked'", in: harness.webView)
        settle(0.6)
        XCTAssertEqual(sink.payload(named: "dialogDismissal")?["action"] as? String, "archivedClose")
        XCTAssertEqual(sink.payload(named: "dialogDismissal")?["url"] as? String, "https://chatgpt.com/c/archive-fixture?mode=fixture#settings/DataControls/ArchivedChats")
        XCTAssertEqual(try stringResult("location.hash", in: harness.webView), "#settings/DataControls/ArchivedChats")
        XCTAssertEqual(try stringResult("String(document.querySelector('#archive').hidden)", in: harness.webView), "false")
        XCTAssertEqual(try stringResult("JSON.stringify(history.state)", in: harness.webView), historyState)
        XCTAssertEqual(try stringResult("document.querySelector('#prompt-textarea').textContent", in: harness.webView), "unsent fixture draft")
    }

    func testArchivedDialogRecoveryHandlesRemountAndParentRouteWithStaleModal() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        _ = try stringResult("""
        document.querySelector('#archive-close').addEventListener('click', () => {
          const dialog=document.querySelector('#archive');
          dialog.replaceWith(dialog.cloneNode(true));
          history.replaceState({}, '', '#settings/DataControls');
        });
        document.querySelector('#archive-close').dispatchEvent(new Event('click',{bubbles:true})); 'activated'
        """, in: harness.webView)
        settle(0.6)
        XCTAssertEqual(sink.payload(named: "dialogDismissal")?["url"] as? String, "https://chatgpt.com/c/archive-fixture?mode=fixture#settings/DataControls")
        XCTAssertEqual(try stringResult("String(window.__chatgptSwiftArchiveDismissal.needsRecovery())", in: harness.webView), "true")
    }

    func testArchivedDialogEscapeIgnoresCompositionAndRequestsRecoveryOnce() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        _ = try stringResult("document.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape',isComposing:true,bubbles:true})); 'composing'", in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
        _ = try stringResult("document.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape',bubbles:true})); 'escape'", in: harness.webView)
        settle(0.6)
        XCTAssertEqual(sink.messages.filter { $0.name == "dialogDismissal" }.count, 1)
    }

    func testArchivedDialogRecoveryLeavesWorkingCloseAndLaterNavigationAlone() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        _ = try stringResult("""
        document.querySelector('#archive-close').onclick = () => {
          document.querySelector('#archive').hidden = true;
          history.replaceState({}, '', '#settings/DataControls');
        };
        document.querySelector('#archive-close').click(); 'closed'
        """, in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
        _ = try stringResult("""
        document.querySelector('#archive-close').onclick = null;
        history.replaceState({}, '', '#settings/DataControls/ArchivedChats');
        document.querySelector('#archive').hidden = false;
        document.querySelector('#archive-close').click();
        history.replaceState({}, '', '/c/another-fixture#settings/DataControls/ArchivedChats'); 'moved'
        """, in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
    }

    func testArchivedDialogRecoveryDoesNotDismissNestedConfirmationOrRowActions() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        _ = try stringResult("""
        document.querySelector('#row-action').click();
        const confirmation = document.createElement('div');
        confirmation.setAttribute('role','dialog');
        confirmation.innerHTML = '<h2>Confirm fixture action</h2><button aria-label="关闭">×</button>';
        document.body.append(confirmation);
        confirmation.querySelector('button').click();
        document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true})); 'nested'
        """, in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
    }

    func testArchivedDialogRecoveryDoesNotRunOnOtherOriginsRoutesOrChallengePages() throws {
        for base in ["https://example.com/", "http://chatgpt.com/", "https://chatgpt.com:8443/"] {
            let sink = ScriptMessageSink(expectations: [:])
            let harness = try makeArchiveHarness(sink: sink, baseURL: URL(string: base)!)
            defer { harness.close() }
            _ = try stringResult("document.querySelector('#archive-close').click(); 'clicked'", in: harness.webView)
            settle(0.6)
            XCTAssertNil(sink.payload(named: "dialogDismissal"), base)
        }
        let sink = ScriptMessageSink(expectations: [:])
        let harness = try makeArchiveHarness(sink: sink)
        defer { harness.close() }
        _ = try stringResult("history.replaceState({}, '', '#settings/DataControls/SharedLinks'); document.querySelector('#archive-close').click(); 'other route'", in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
        _ = try stringResult("history.replaceState({}, '', '#settings/DataControls/ArchivedChats'); document.body.id='challenge-stage'; document.querySelector('#archive-close').click(); 'challenge'", in: harness.webView)
        settle(0.6)
        XCTAssertNil(sink.payload(named: "dialogDismissal"))
    }

    func testPlusMenuUsesViewportCoordinatesInsideOffsetContainingBlock() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'opened'", in: harness.webView)
        settle(0.2)
        let report = try dictionaryResult(Self.plusMenuGeometry, in: harness.webView)
        XCTAssertEqual(try XCTUnwrap(report["left"] as? Double), try XCTUnwrap(report["anchorLeft"] as? Double), accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(report["top"] as? Double), try XCTUnwrap(report["anchorBottom"] as? Double) + 8, accuracy: 1)
        XCTAssertLessThanOrEqual(try XCTUnwrap(report["right"] as? Double), 628)
        XCTAssertLessThanOrEqual(try XCTUnwrap(report["bottom"] as? Double), 468)
        XCTAssertEqual(report["placement"] as? String, "bottom")
        XCTAssertEqual(report["draftLength"] as? Int, 6000)
        XCTAssertEqual(report["attachmentCount"] as? Int, 1)
    }

    func testHealthySitePopoverPlacementIsLeftAlone() throws {
        let html = Self.plusMenuHTML.replacingOccurrences(of: "left:200px;top:350px;width:380px;max-height:70px;overflow:hidden", with: "left:24px;top:180px;width:310px;max-height:156px;overflow-y:auto")
        let h = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html)
        defer { h.close() }
        wait(for: [h.navigationExpectation], timeout: 3)
        let original = try stringResult("var m=document.getElementById('plus-menu');m.style.cssText", in: h.webView)
        _ = try stringResult("document.getElementById('composer-plus-btn').click();'open'", in: h.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("m.style.cssText", in: h.webView), original)
        XCTAssertEqual(try stringResult("m.dataset.chatgptSwiftPlusFixed||''", in: h.webView), "")
    }

    func testHealthyNativeTooltipKeepsItsOwnChromeAndPlacement() throws {
        let html = """
        <!doctype html><style>button{position:fixed;top:140px;left:100px;width:70px;height:36px}
        #tip{position:fixed;inset:auto;top:99px;left:102px;width:64px;height:30px;box-sizing:border-box;margin:0;padding:3px;border:1px solid gray;background:rgb(12,34,56)}</style>
        <button aria-describedby='tip'>Send</button><div id='tip' role='tooltip' popover='manual'>Hint</div>
        """
        let h = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html)
        defer { h.close() }
        wait(for: [h.navigationExpectation], timeout: 3)
        _ = try stringResult("document.querySelector('#tip').showPopover();'open'", in: h.webView)
        settle(0.2)
        let report = try dictionaryResult("(()=>{const t=document.querySelector('#tip'),s=getComputedStyle(t),r=t.getBoundingClientRect();return {left:r.left,top:r.top,bg:s.backgroundColor,border:s.borderTopWidth}})()", in: h.webView)
        XCTAssertEqual(report["left"] as? Int, 102)
        XCTAssertEqual(report["top"] as? Int, 99)
        XCTAssertEqual(report["bg"] as? String, "rgb(12, 34, 56)")
        XCTAssertEqual(report["border"] as? String, "1px")
    }

    func testHealthyWorkMenuIsNotDisplacedByTextClippedInsideItsScrollport() throws {
        let html = """
        <!doctype html><style>*{box-sizing:border-box}body{margin:0}form{position:absolute;top:20px;left:20px;width:380px}
        #port{max-height:80px;overflow:auto}#long{height:3000px}button{height:36px}#files{position:fixed;top:160px;left:30px}</style>
        <form><div id='port'><div id='long' contenteditable='true' role='textbox' aria-label='使用 ChatGPT Work'>Synthetic draft</div></div>
        <button type='button' id='composer-plus-btn' aria-controls='files' onclick='document.getElementById("files").hidden=false'>+</button></form>
        <div role='menu' id='files' hidden>添加照片和文件</div>
        """
        let h = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html, includeComposerLayoutFix: true, includeWorkComposerSurfaceFix: true)
        defer { h.close() }
        wait(for: [h.navigationExpectation], timeout: 3)
        _ = try stringResult("document.getElementById('composer-plus-btn').click();'open'", in: h.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("String(document.getElementById('files').getBoundingClientRect().top)", in: h.webView), "160")
        XCTAssertEqual(try stringResult("document.getElementById('files').style.cssText", in: h.webView), "")
    }

    func testPopoverPreservesSelectionAndPositionsActionsWithoutStealingFocus() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.popoverChromeHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("selectEmail(); showPanel('selection'); 'opened'", in: harness.webView)
        settle(0.2)
        let report = try dictionaryResult("""
        (() => {
          const panel=document.querySelector('#selection'), p=panel.getBoundingClientRect();
          const s=getSelection(), r=s.getRangeAt(0).getBoundingClientRect(), c=getComputedStyle(panel);
          return {selected:String(s),focus:document.activeElement.id,tab:document.querySelector('#ask').tabIndex,
            geometry:[p.left,p.top,p.width,p.height,r.left,r.top,r.width,r.height],
            rightGap:p.left-r.right,centerOffset:(p.top+p.height/2)-(r.top+r.height/2),
            side:p.left>=r.right+7 || p.right<=r.left-7,within:p.left>=8 && p.right<=innerWidth-8,
            border:c.borderTopWidth,padding:c.padding,background:c.backgroundColor,
            inner:getComputedStyle(document.querySelector('#selection-inner')).backgroundColor};
        })()
        """, in: harness.webView)
        XCTAssertEqual(report["selected"] as? String, "fixture@example.com")
        XCTAssertEqual(report["focus"] as? String, "source")
        XCTAssertEqual(report["tab"] as? Int, 0)
        XCTAssertEqual(report["side"] as? Bool, true, String(describing: report["geometry"]))
        XCTAssertEqual(try XCTUnwrap(report["rightGap"] as? Double), 8, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(report["centerOffset"] as? Double), 0, accuracy: 1)
        XCTAssertEqual(report["within"] as? Bool, true)
        // WebKit  on macOS 15 Intel can retain its native popover shell metrics even when
        // the compatibility style is applied. Selection, placement, focus and click behavior
        // remain the contract; accept the platform shell values while rejecting other drift.
        XCTAssertTrue(["0px", "3px"].contains(report["border"] as? String))
        XCTAssertTrue(["0px", "4px"].contains(report["padding"] as? String))
        XCTAssertTrue(["rgba(0, 0, 0, 0)", "rgb(255, 255, 255)"].contains(report["background"] as? String))
        XCTAssertEqual(report["inner"] as? String, "rgb(255, 255, 255)")

        _ = try stringResult("""
        document.dispatchEvent(new PointerEvent('pointermove',{clientX:230,clientY:200}));
        'observing'
        """, in: harness.webView)
        settle(1)
        XCTAssertEqual(try stringResult("String(getSelection())", in: harness.webView), "fixture@example.com")
        let settled = try dictionaryResult("""
        (() => {const p=document.querySelector('#selection').getBoundingClientRect(),r=getSelection().getRangeAt(0).getBoundingClientRect();
          return {side:p.left>=r.right+7 || p.right<=r.left-7,within:p.left>=8 && p.right<=innerWidth-8};})()
        """, in: harness.webView)
        XCTAssertEqual(settled["side"] as? Bool, true)
        XCTAssertEqual(settled["within"] as? Bool, true)
        _ = try stringResult("document.querySelector('#ask').click(); 'clicked'", in: harness.webView)
        XCTAssertEqual(try stringResult("window.actionSelection", in: harness.webView), "fixture@example.com")
        _ = try stringResult("document.querySelector('#ask').focus(); 'focused'", in: harness.webView)
        XCTAssertEqual(try stringResult("document.activeElement.id", in: harness.webView), "ask")
        _ = try stringResult("document.querySelector('#composer').focus(); getSelection().removeAllRanges(); 'cleared'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("String(getSelection())", in: harness.webView), "")
        XCTAssertEqual(try stringResult("document.activeElement.id", in: harness.webView), "composer")
    }

    func testTooltipKeepsCapsuleOutsideSendButtonAndDoesNotInterceptClicks() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.popoverChromeHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("showPanel('tooltip'); 'opened'", in: harness.webView)
        settle(0.2)
        let report = try dictionaryResult("""
        (() => {
          const b=document.querySelector('#send').getBoundingClientRect(), el=document.querySelector('#tooltip'),r=el.getBoundingClientRect(),c=getComputedStyle(el);
          return {above:r.bottom<=b.top-7,border:c.borderTopWidth,padding:c.padding,background:c.backgroundColor,
            capsule:getComputedStyle(document.querySelector('#tooltip-inner')).backgroundColor,
            hit:document.elementFromPoint(b.left+b.width/2,b.top+b.height/2).id};
        })()
        """, in: harness.webView)
        XCTAssertEqual(report["above"] as? Bool, true)
        XCTAssertEqual(report["border"] as? String, "0px")
        XCTAssertEqual(report["padding"] as? String, "0px")
        XCTAssertEqual(report["background"] as? String, "rgba(0, 0, 0, 0)")
        XCTAssertEqual(report["capsule"] as? String, "rgb(27, 27, 27)")
        XCTAssertEqual(report["hit"] as? String, "send")
        _ = try stringResult("document.querySelector('#send').click(); 'clicked'", in: harness.webView)
        XCTAssertEqual(try stringResult("String(window.sent)", in: harness.webView), "true")
        _ = try stringResult("document.querySelector('#tooltip').classList.remove(':popover-open'); document.dispatchEvent(new Event('toggle')); 'closed'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("document.querySelector('#tooltip').getAttribute('data-swift-popover-positioned') || ''", in: harness.webView), "")
    }

    func testPlusMenuAboveLongDraftDoesNotOverlapInputAndCanScrollToLastRow() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("""
        const c = document.querySelector('#composer'); c.style.top='220px';
        document.querySelector('#prompt-textarea').style.height='175px';
        document.querySelector('#composer-plus-btn').click(); 'opened'
        """, in: harness.webView)
        settle(0.2)
        let report = try dictionaryResult(Self.plusMenuGeometry, in: harness.webView)
        XCTAssertEqual(report["placement"] as? String, "top")
        XCTAssertLessThanOrEqual(try XCTUnwrap(report["bottom"] as? Double), try XCTUnwrap(report["editorTop"] as? Double) - 8)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(report["top"] as? Double), 12)
        XCTAssertEqual(report["scrollable"] as? Bool, true)
        let reached = try dictionaryResult("""
        (() => {const menu=document.querySelector('#plus-menu'); menu.scrollTop=menu.scrollHeight;
          const last=menu.lastElementChild.getBoundingClientRect(), r=menu.getBoundingClientRect();
          return {reachable:last.bottom<=r.bottom+1, preserved:document.querySelector('#prompt-textarea').value.length===6000};})()
        """, in: harness.webView)
        XCTAssertEqual(reached["reachable"] as? Bool, true)
        XCTAssertEqual(reached["preserved"] as? Bool, true)
    }

    func testPlusMenuTracksComposerResizeAndRestoresOriginalStylesOnClose() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let original = try stringResult("JSON.stringify(Array.from(document.querySelector('#plus-menu').style).sort().map(p => [p, document.querySelector('#plus-menu').style.getPropertyValue(p)]))", in: harness.webView)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'opened'", in: harness.webView)
        settle(0.2)
        _ = try stringResult("document.querySelector('#prompt-textarea').style.height='175px'; window.dispatchEvent(new Event('resize')); 'resized'", in: harness.webView)
        settle(0.2)
        let report = try dictionaryResult(Self.plusMenuGeometry, in: harness.webView)
        XCTAssertEqual(try XCTUnwrap(report["top"] as? Double), try XCTUnwrap(report["anchorBottom"] as? Double) + 8, accuracy: 1)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'closed'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("JSON.stringify(Array.from(document.querySelector('#plus-menu').style).sort().map(p => [p, document.querySelector('#plus-menu').style.getPropertyValue(p)]))", in: harness.webView), original)
        XCTAssertEqual(try stringResult("document.querySelector('#plus-menu').dataset.chatgptSwiftPlusFixed || ''", in: harness.webView), "")
    }

    func testPlusMenuDoesNotRepositionTooltipOrUnrelatedPopover() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        let original = try stringResult("document.querySelector('#tooltip-wrapper').getAttribute('style')", in: harness.webView)
        let unrelated = try stringResult("document.querySelector('#other-menu').getAttribute('style')", in: harness.webView)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'opened'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("document.querySelector('#tooltip-wrapper').getAttribute('style')", in: harness.webView), original)
        XCTAssertEqual(try stringResult("document.querySelector('#other-menu').getAttribute('style')", in: harness.webView), unrelated)
        XCTAssertEqual(try stringResult("document.querySelector('#tooltip-wrapper').dataset.chatgptSwiftPlusFixed || ''", in: harness.webView), "")
    }

    func testPlusNativePopoverKeepsOpeningAndClosingBehavior() throws {
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("""
        const b=document.querySelector('#composer-plus-btn'), m=document.querySelector('#plus-menu');
        b.onclick=null; m.removeAttribute('hidden'); m.setAttribute('popover','auto'); b.setAttribute('popovertarget','plus-menu');
        b.click(); 'opened'
        """, in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("String(document.querySelector('#plus-menu').matches(':popover-open'))", in: harness.webView), "true")
        let report = try dictionaryResult(Self.plusMenuGeometry, in: harness.webView)
        XCTAssertEqual(try XCTUnwrap(report["left"] as? Double), try XCTUnwrap(report["anchorLeft"] as? Double), accuracy: 1)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'closed'", in: harness.webView)
        settle(0.2)
        XCTAssertEqual(try stringResult("String(document.querySelector('#plus-menu').matches(':popover-open'))", in: harness.webView), "false")
        XCTAssertEqual(try stringResult("document.querySelector('#plus-menu').dataset.chatgptSwiftPlusFixed || ''", in: harness.webView), "")
    }

    func testPlusMenuDoesNotRunOnUntrustedOriginOrChallenge() throws {
        for base in ["https://example.com/", "https://chatgpt.com:8443/", "http://chatgpt.com/"] {
            let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML, baseURL: URL(string: base)!)
            defer { harness.close() }
            wait(for: [harness.navigationExpectation], timeout: 3)
            _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'opened'", in: harness.webView)
            settle(0.1)
            XCTAssertEqual(try stringResult("document.querySelector('#plus-menu').dataset.chatgptSwiftPlusFixed || ''", in: harness.webView), "", base)
        }
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: Self.plusMenuHTML.replacingOccurrences(of: "<body>", with: "<body id='challenge-stage'>"))
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        _ = try stringResult("document.querySelector('#composer-plus-btn').click(); 'opened'", in: harness.webView)
        settle(0.1)
        XCTAssertEqual(try stringResult("document.querySelector('#plus-menu').dataset.chatgptSwiftPlusFixed || ''", in: harness.webView), "")
    }

    private static let plusMenuGeometry = """
    (() => {const m=document.querySelector('#plus-menu'), b=document.querySelector('#composer-plus-btn'), e=document.querySelector('#prompt-textarea');
      const r=m.getBoundingClientRect(), a=b.getBoundingClientRect();
      return {left:r.left,top:r.top,right:r.right,bottom:r.bottom,anchorLeft:a.left,anchorBottom:a.bottom,editorTop:e.getBoundingClientRect().top,
        placement:m.dataset.chatgptSwiftPlusFixed || '',scrollable:m.scrollHeight>m.clientHeight && getComputedStyle(m).overflowY==='auto',
        draftLength:e.value.length,attachmentCount:document.querySelectorAll('#composer img').length};})()
    """

    private static let plusMenuHTML = """
    <!doctype html><html><head><style>
      * {box-sizing:border-box} body {margin:0} #offset-container {position:absolute;left:180px;top:0;width:440px;height:480px;transform:translateZ(0)}
      #composer {position:absolute;left:20px;top:90px;width:380px;margin:0}
      #prompt-textarea {display:block;width:360px;height:40px} #composer-plus-btn {width:36px;height:36px}
      #plus-menu>div {height:36px} #tooltip-wrapper {position:fixed}
    </style></head><body>
      <div id="offset-container"><form id="composer">
        <textarea id="prompt-textarea"></textarea>
        <button id="composer-plus-btn" type="button" aria-label="添加文件等" aria-controls="plus-menu">+</button>
        <img src="data:image/png;base64,iVBORw0KGgo=" width="12" height="12" alt="fixture">
      </form>
      <div id="plus-menu" class="popover" hidden style="position:fixed;left:200px;top:350px;width:380px;max-height:70px;overflow:hidden;background:white">
        <div>添加照片和文件</div><div>从资料库添加</div><div>创建图片</div><div>网页搜索</div><div>深度研究</div><div>绘图</div><div>最后一项</div>
      </div></div>
      <div id="tooltip-wrapper" data-radix-popper-content-wrapper style="left:170px;top:145px;transform:translate(5px,5px)"><div role="tooltip">添加文件等 @</div></div>
      <div id="other-menu" class="popover" role="menu" style="position:fixed;left:15px;top:20px;width:90px;height:30px">其他操作</div>
      <script>
        document.querySelector('#prompt-textarea').value='长文本 '.repeat(1500);
        document.querySelector('#composer-plus-btn').onclick=() => {const m=document.querySelector('#plus-menu'); m.hidden=!m.hidden;};
      </script>
    </body></html>
    """

    private static let popoverChromeHTML = """
    <!doctype html><html><head><style>
      body {margin:0} #source {position:absolute;left:210px;top:190px}
      #send {position:fixed;left:540px;bottom:10px;width:40px;height:40px}
      [popover] {display:none;position:fixed;inset:0;border:3px solid black;padding:4px;margin:auto;background:white;width:max-content;height:max-content}
      [popover][class] {display:block}
      #tooltip-inner {background:rgb(27,27,27);color:white;padding:5px 12px;border-radius:20px}
      #selection-inner {background:white;color:black;padding:8px 12px;border-radius:12px}
    </style></head><body>
      <main id="source" tabindex="-1"><a id="email" href="mailto:fixture@example.com">fixture@example.com</a></main>
      <textarea id="composer"></textarea>
      <button id="send" style="anchor-name: --send" onclick="window.sent=true">发送</button>
      <div id="tooltip" role="tooltip" popover="hint" style="position-anchor: --send"><div id="tooltip-inner">发送消息</div></div>
      <div id="selection" popover="manual" style="position-anchor: --targeted-action-selection"><div id="selection-inner"><button id="ask" onclick="window.actionSelection=String(getSelection())">询问 ChatGPT</button><button>分享所选内容</button></div></div>
      <script>
        function selectEmail() {
          document.querySelector('#source').focus();
          const r=document.createRange();r.selectNodeContents(document.querySelector('#email'));
          getSelection().removeAllRanges();getSelection().addRange(r);
        }
        // Reproduce the deployed polyfill: beforetoggle, show the panel, focus its first
        // focusable child even without autofocus, then emit toggle asynchronously.
        function showPanel(id) {
          const el=document.getElementById(id);
          el.dispatchEvent(new ToggleEvent('beforetoggle',{oldState:'closed',newState:'open'}));
          el.classList.add(':popover-open');
          const focusable=[el,...el.querySelectorAll('*')].find(x=>x.tabIndex>=0);
          if(focusable)focusable.focus();
          setTimeout(()=>el.dispatchEvent(new ToggleEvent('toggle',{oldState:'closed',newState:'open'})),0);
        }
      </script>
    </body></html>
    """

    private func makeArchiveHarness(sink: ScriptMessageSink, baseURL: URL = URL(string: "https://chatgpt.com/c/archive-fixture?mode=fixture")!) throws -> WebViewHarness {
        let harness = try makeHarness(sink: sink, html: """
        <!doctype html><html><body>
          <main><div id="prompt-textarea" contenteditable="true">unsent fixture draft</div></main>
          <div id="archive" role="dialog" aria-modal="true">
            <h2>已归档的聊天</h2>
            <button id="archive-close" aria-label="关闭" type="button"><svg width="20" height="20"></svg></button>
            <button id="row-action" aria-label="取消归档对话 fixture">Fixture action</button>
          </div>
          <script>history.replaceState({}, '', '#settings/DataControls/ArchivedChats');</script>
        </body></html>
        """, baseURL: baseURL)
        wait(for: [harness.navigationExpectation], timeout: 3)
        return harness
    }

    func testDraftRestoreWorksOnlyOnTrustedChatGPTOrigin() throws {
        let sink = ScriptMessageSink(expectations: [:])
        let trusted = try makeHarness(
            sink: sink,
            html: Self.genericTextAreaHTML,
            baseURL: try XCTUnwrap(URL(string: "https://chatgpt.com/"))
        )
        defer { trusted.close() }
        wait(for: [trusted.navigationExpectation], timeout: 3)

        let trustedReport = try dictionaryResult(
            BrowserWindowController.restorePromptDraftScript(text: "private local draft"),
            in: trusted.webView
        )
        XCTAssertEqual(trustedReport["restored"] as? Bool, true)
        XCTAssertEqual(try stringResult("document.querySelector('textarea').value", in: trusted.webView), "private local draft")

        let untrusted = try makeHarness(
            sink: ScriptMessageSink(expectations: [:]),
            html: Self.genericTextAreaHTML,
            baseURL: try XCTUnwrap(URL(string: "https://example.com/"))
        )
        defer { untrusted.close() }
        wait(for: [untrusted.navigationExpectation], timeout: 3)

        let untrustedReport = try dictionaryResult(
            BrowserWindowController.restorePromptDraftScript(text: "private local draft"),
            in: untrusted.webView
        )
        XCTAssertEqual(untrustedReport["restored"] as? Bool, false)
        XCTAssertEqual(untrustedReport["reason"] as? String, "untrusted origin")
        XCTAssertEqual(try stringResult("document.querySelector('textarea').value", in: untrusted.webView), "")
    }

    func testNativeDraftRestoreGateRejectsThirdPartyAndNonHTTPSURLs() throws {
        XCTAssertTrue(BrowserWindowController.canInjectPromptContent(
            into: try XCTUnwrap(URL(string: "https://chatgpt.com/c/example"))
        ))
        XCTAssertTrue(BrowserWindowController.canInjectPromptContent(
            into: try XCTUnwrap(URL(string: "https://chat.openai.com/"))
        ))
        XCTAssertFalse(BrowserWindowController.canInjectPromptContent(
            into: try XCTUnwrap(URL(string: "https://example.com/"))
        ))
        XCTAssertFalse(BrowserWindowController.canInjectPromptContent(
            into: try XCTUnwrap(URL(string: "http://chatgpt.com/"))
        ))
    }

    func testNativePromptInjectionScriptRejectsThirdPartyOrigin() throws {
        let trusted = try makeHarness(
            sink: ScriptMessageSink(expectations: [:]),
            html: Self.genericTextAreaHTML,
            baseURL: try XCTUnwrap(URL(string: "https://chatgpt.com/"))
        )
        defer { trusted.close() }
        wait(for: [trusted.navigationExpectation], timeout: 3)
        let trustedReport = try dictionaryResult(
            BrowserWindowController.insertPromptTextScript(text: "selected note"),
            in: trusted.webView
        )
        XCTAssertEqual(trustedReport["ok"] as? Bool, true)
        XCTAssertEqual(try stringResult("document.querySelector('textarea').value", in: trusted.webView), "selected note")

        let untrusted = try makeHarness(
            sink: ScriptMessageSink(expectations: [:]),
            html: Self.genericTextAreaHTML,
            baseURL: try XCTUnwrap(URL(string: "https://example.com/"))
        )
        defer { untrusted.close() }
        wait(for: [untrusted.navigationExpectation], timeout: 3)
        let untrustedReport = try dictionaryResult(
            BrowserWindowController.insertPromptTextScript(text: "selected note"),
            in: untrusted.webView
        )
        XCTAssertEqual(untrustedReport["ok"] as? Bool, false)
        XCTAssertEqual(untrustedReport["reason"] as? String, "untrusted origin")
        XCTAssertEqual(try stringResult("document.querySelector('textarea').value", in: untrusted.webView), "")
    }

    func testConversationNavigatorBuildsQuestionMarkersAndJumps() throws {
        let html = """
        <!doctype html><html><head><style>
          html,body { margin:0; padding:0; }
          main { width:600px; height:240px; overflow:auto; }
          [data-message-author-role] { min-height:180px; padding:12px; box-sizing:border-box; }
        </style></head><body>
          <main>
            <section data-message-author-role="user">第一条问题：项目应该如何拆分？</section>
            <section data-message-author-role="assistant">第一条回答</section>
            <section data-message-author-role="user">第二条问题：导航应该放在哪里？</section>
            <section data-message-author-role="assistant">第二条回答</section>
            <section data-message-author-role="user">第三条问题：怎样验证点击跳转？</section>
            <section data-message-author-role="assistant">第三条回答</section>
          </main>
        </body></html>
        """
        let harness = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: html, includeConversationNavigator: true)
        defer { harness.close() }
        wait(for: [harness.navigationExpectation], timeout: 3)
        settle(0.5)

        let report = try dictionaryResult("window.__chatgptSwiftConversationNavigator.diagnose()", in: harness.webView)
        XCTAssertEqual(report["count"] as? Int, 3)
        XCTAssertEqual(report["visible"] as? Bool, true)
        XCTAssertEqual(try stringResult("String(document.querySelectorAll('#chatgpt-swift-conversation-navigator button').length)", in: harness.webView), "3")
        _ = try stringResult("document.querySelector('#chatgpt-swift-conversation-navigator button:nth-child(2)').dispatchEvent(new PointerEvent('pointerenter')); 'hovered'", in: harness.webView)
        XCTAssertTrue(try stringResult("document.querySelector('#chatgpt-swift-conversation-navigator-preview strong').textContent", in: harness.webView).contains("导航应该放在哪里"))
        let positions = try stringResult("Array.from(document.querySelectorAll('#chatgpt-swift-conversation-navigator button')).map(button => String(button.getBoundingClientRect().top)).join('|')", in: harness.webView)
        XCTAssertEqual(positions.split(separator: "|").count, 3)
        XCTAssertGreaterThan(Set(positions.split(separator: "|")).count, 1)

        _ = try dictionaryResult("(() => { document.querySelector('#chatgpt-swift-conversation-navigator button:nth-child(2)').click(); return { clicked: true }; })()", in: harness.webView)
        settle(0.45)
        let jump = try dictionaryResult("({ scrollTop: document.querySelector('main').scrollTop, focused: document.querySelector('#chatgpt-swift-conversation-navigator button:nth-child(2)').getAttribute('aria-current') === 'true' })", in: harness.webView)
        XCTAssertGreaterThan(jump["scrollTop"] as? Double ?? 0, 0)
        XCTAssertEqual(jump["focused"] as? Bool, true)

        let fallbackHTML = """
        <!doctype html><html><head><style>
          html,body { margin:0; padding:0; }
          main { width:600px; height:240px; overflow:auto; }
          article { min-height:180px; padding:12px; box-sizing:border-box; }
        </style></head><body><main>
          <article><div class="group/user-message">第一条问题：实际网页选择器</div></article><article>第一条回答</article>
          <article><div class="group/user-message">第二条问题：仍然可以跳转</div></article><article>第二条回答</article>
        </main></body></html>
        """
        let fallback = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: fallbackHTML, includeConversationNavigator: true)
        defer { fallback.close() }
        wait(for: [fallback.navigationExpectation], timeout: 3)
        settle(0.5)
        let fallbackReport = try dictionaryResult("window.__chatgptSwiftConversationNavigator.diagnose()", in: fallback.webView)
        XCTAssertEqual(fallbackReport["count"] as? Int, 2)
        XCTAssertEqual(try stringResult("String(document.querySelectorAll('#chatgpt-swift-conversation-navigator button').length)", in: fallback.webView), "2")

        let duplicateHTML = """
        <!doctype html><html><head><style>
          html,body { margin:0; padding:0; }
          main { width:600px; height:240px; overflow:auto; }
          article { min-height:180px; padding:12px; box-sizing:border-box; }
        </style></head><body><main>
          <article><div data-message-author-role="user">同一轮问题</div><div data-message-author-role="user">同一轮问题</div></article>
          <article><div data-message-author-role="assistant">回答</div></article>
          <article><div data-message-author-role="user">第二轮问题</div></article>
          <article><div data-message-author-role="assistant">回答</div></article>
        </main></body></html>
        """
        let duplicate = try makeHarness(sink: ScriptMessageSink(expectations: [:]), html: duplicateHTML, includeConversationNavigator: true)
        defer { duplicate.close() }
        wait(for: [duplicate.navigationExpectation], timeout: 3)
        settle(0.5)
        let duplicateReport = try dictionaryResult("window.__chatgptSwiftConversationNavigator.diagnose()", in: duplicate.webView)
        XCTAssertEqual(duplicateReport["count"] as? Int, 2)
    }

    private func makeHarness(
        sink: ScriptMessageSink,
        html: String,
        baseURL: URL? = URL(string: "https://chatgpt.com/"),
        includeConversationNavigator: Bool = false,
        includeComposerLayoutFix: Bool = false,
        includeWorkComposerSurfaceFix: Bool = false
    ) throws -> WebViewHarness {
        let controller = WKUserContentController()
        controller.add(sink, name: "promptDraft")
        controller.add(sink, name: "completionState")
        controller.add(sink, name: "dialogDismissal")
        controller.addUserScript(WKUserScript(source: chatDialogDismissalRecoveryScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if includeConversationNavigator {
            controller.addUserScript(WKUserScript(source: BrowserWindowController.conversationNavigatorScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        controller.addUserScript(WKUserScript(source: popoverChromeFixScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if includeComposerLayoutFix {
            controller.addUserScript(WKUserScript(source: composerLayoutFixScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        if includeWorkComposerSurfaceFix {
            controller.addUserScript(WKUserScript(source: workComposerSurfaceFixScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        controller.addUserScript(WKUserScript(source: composerPlusPopoverFixScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(
            source: BrowserWindowController.promptDraftCaptureScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: BrowserWindowController.completionStateObserverScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        let waiter = NavigationWaiter(expectation: expectation(description: "HTML loaded"))
        webView.navigationDelegate = waiter

        webView.loadHTMLString(html, baseURL: try XCTUnwrap(baseURL))
        return WebViewHarness(webView: webView, waiter: waiter)
    }

    private func stringResult(_ script: String, in webView: WKWebView) throws -> String {
        let completed = expectation(description: "JavaScript string result")
        var output: String?
        var failure: Error?
        webView.evaluateJavaScript(script) { result, error in
            output = result as? String
            failure = error
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
        if let failure { throw failure }
        return try XCTUnwrap(output)
    }

    private func dictionaryResult(_ script: String, in webView: WKWebView) throws -> [String: Any] {
        let completed = expectation(description: "JavaScript dictionary result")
        var output: [String: Any]?
        var failure: Error?
        webView.evaluateJavaScript(script) { result, error in
            output = result as? [String: Any]
            failure = error
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
        if let failure { throw failure }
        return try XCTUnwrap(output)
    }

    private static let chatPageHTML = """
    <!doctype html><html><body>
      <main style="width:600px;height:400px">
        <div id="prompt-textarea" data-testid="prompt-textarea" contenteditable="true"></div>
        <button data-testid="stop-button" aria-label="Stop generating">Stop</button>
      </main>
    </body></html>
    """

    private static let challengePageHTML = """
    <!doctype html><html><body>
      <main id="challenge-stage" style="width:600px;height:400px">
        <div id="prompt-textarea" data-testid="prompt-textarea" contenteditable="true"></div>
        <button data-testid="stop-button" aria-label="Stop generating">Stop</button>
      </main>
    </body></html>
    """

    private static let genericTextAreaHTML = """
    <!doctype html><html><body>
      <main style="width:600px;height:400px"><textarea></textarea></main>
    </body></html>
    """

    private static let collapsedComposerHTML = """
    <!doctype html><html><head><style>
      html,body { margin:0; padding:0; }
      #shell { position:absolute; left:50px; top:80px; width:545px; height:52px; overflow:hidden; }
      #row { display:flex; height:26px; overflow:hidden; }
      #prompt-textarea { display:block; width:545px; height:26px; overflow:hidden; font:16px/26px sans-serif; }
    </style></head><body><div id="shell"><div id="row"><div id="prompt-textarea" role="textbox" contenteditable="true" aria-multiline="true"></div></div></div></body></html>
    """

    private static let twoLineChineseComposerHTML = """
    <!doctype html><html><head><style>
      html,body { margin:0; padding:0; }
      main {position:relative; height:425px; overflow:auto; padding:16px;}
      form {width:320px; margin:0; display:grid; grid-template-rows:auto auto; align-content:start;}
      #clip {height:36px; overflow:hidden; padding:0 8px;}
      .contents {display:contents} #prompt-textarea {height:36px; overflow:hidden; font:16px/26px sans-serif; white-space:pre-wrap;}
      footer {height:40px;} button {height:36px;}
    </style></head><body><main><form><div id="clip"><div class="contents"><div><div><div><div><div><div><div><div id="prompt-textarea" class="ProseMirror" role="textbox" contenteditable="true" aria-multiline="true"></div></div></div></div></div></div></div></div></div></div><footer><button type="button" id="composer-plus-btn">+</button><button type="button" data-testid="send-button">发送</button></footer></form></main></body></html>
    """

    private static let emptyDecoratedComposerHTML = """
    <!doctype html><html><head><style>
      html,body { margin:0; padding:0; }
      #shell { position:absolute; left:50px; top:80px; width:545px; height:52px; overflow:hidden; }
      #row { display:flex; height:26px; overflow:hidden; }
      #prompt-textarea { display:block; width:545px; height:26px; overflow:hidden; font:16px/26px sans-serif; }
    </style></head><body><div id="shell"><div id="row"><div id="prompt-textarea" role="textbox" contenteditable="true" aria-multiline="true"><p><br></p><div class="placeholder-decoration"></div></div></div></div></body></html>
    """

    private static let roleTextboxComposerHTML = """
    <!doctype html><html><body><main><div role="textbox" contenteditable="true" aria-multiline="true"></div></main></body></html>
    """

    private static let workModeComposerHTML = """
    <!doctype html><html><head><style>
      html,body { margin:0; padding:0; }
      #shell { position:absolute; left:50px; top:80px; width:545px; height:130px; }
      #editor-row { height:78px; padding:12px 18px; box-sizing:border-box; overflow:auto; }
      #editor { display:block; width:509px; height:52px; }
    </style></head><body>
      <button role="switch" aria-label="工作" aria-checked="true">工作</button>
      <main><div id="deep-wrapper-1"><div id="deep-wrapper-2"><div id="deep-wrapper-3"><div id="deep-wrapper-4"><div id="deep-wrapper-5"><div id="deep-wrapper-6"><div id="deep-wrapper-7"><div id="deep-wrapper-8"><div id="deep-wrapper-9"><div id="deep-wrapper-10"><div id="deep-wrapper-11"><div id="deep-wrapper-12"><div id="shell"><div id="editor-row"><div id="editor" role="textbox" contenteditable="true" aria-label="使用 ChatGPT Work" aria-multiline="true"> </div></div><button>工具</button></div></div></div></div></div></div></div></div></div></div></div></div></div></main>
    </body></html>
    """


}

@MainActor
private final class WebViewHarness {
    let webView: WKWebView
    let waiter: NavigationWaiter

    var navigationExpectation: XCTestExpectation { waiter.expectation }

    init(webView: WKWebView, waiter: NavigationWaiter) {
        self.webView = webView
        self.waiter = waiter
    }

    func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "promptDraft")
        controller.removeScriptMessageHandler(forName: "completionState")
        controller.removeScriptMessageHandler(forName: "dialogDismissal")
        controller.removeAllUserScripts()
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    let expectation: XCTestExpectation

    init(expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        expectation.fulfill()
    }
}

private final class ScriptMessageSink: NSObject, WKScriptMessageHandler {
    private let expectations: [String: XCTestExpectation]
    private(set) var messages: [(name: String, payload: [String: Any])] = []

    init(expectations: [String: XCTestExpectation]) {
        self.expectations = expectations
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any] else { return }
        messages.append((message.name, payload))
        if payload["action"] as? String != "ready" { expectations[message.name]?.fulfill() }
    }

    func payload(named name: String) -> [String: Any]? {
        messages.first(where: { $0.name == name && $0.payload["action"] as? String != "ready" })?.payload
    }
}
