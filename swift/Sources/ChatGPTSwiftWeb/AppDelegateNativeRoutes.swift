import AppKit

extension AppDelegate {
    @objc func restoreSavedDraftAction(_ sender: Any?) {
        guard !profileMutationInProgress, ProfileStore.pendingDataMutation == nil else { return }
        (BrowserWindowController.keyWindowController() ?? mainController)?.restoreSavedDraft(sender)
    }

    @objc func clearSavedDraftAction(_ sender: Any?) {
        guard !profileMutationInProgress, ProfileStore.pendingDataMutation == nil else { return }
        BrowserWindowController.clearProfileDrafts(profileID: ProfileStore.currentProfileID())
        refreshNativeUtilityWindows()
    }

    @objc func focusPromptAction(_ sender: Any?) {
        guard !profileMutationInProgress,
              ProfileStore.pendingDataMutation == nil,
              !ProfileStore.metadataRecoveryRequired else { return }
        guard let controller = BrowserWindowController.keyWindowController() ?? mainController else {
            return
        }
        controller.focusPromptComposer()
    }

    @objc func insertNotesContextAction(_ sender: Any?) {
        guard !notesReadInProgress,
              !profileMutationInProgress,
              ProfileStore.pendingDataMutation == nil,
              !ProfileStore.metadataRecoveryRequired else { return }
        guard let controller = BrowserWindowController.keyWindowController() ?? mainController else {
            return
        }
        guard BrowserWindowController.canInjectPromptContent(into: controller.currentURL()) else {
            presentNotesContextError("为保护备忘录内容，请先在当前窗口打开 ChatGPT 页面。", for: controller)
            return
        }
        notesReadInProgress = true
        controller.setStatus("正在读取备忘录…", showsProgress: false)
        NotesContextReader.readSelectedNote { result in
            DispatchQueue.main.async {
                guard !self.profileMutationInProgress,
                      ProfileStore.pendingDataMutation == nil,
                      !controller.isDisposing else {
                    self.notesReadInProgress = false
                    return
                }
                switch result {
                case .success(let context):
                    controller.insertTextIntoPrompt(context) { errorText in
                        self.notesReadInProgress = false
                        if let errorText {
                            controller.setStatus("上下文插入失败", showsProgress: false)
                            self.presentNotesContextError(errorText, for: controller)
                        } else {
                            controller.setStatus("备忘录上下文已插入", showsProgress: false)
                        }
                    }
                case .failure(let error):
                    self.notesReadInProgress = false
                    controller.setStatus("备忘录上下文插入失败", showsProgress: false)
                    self.presentNotesContextError(error, for: controller)
                }
            }
        }
    }

    private func presentNotesContextError(_ error: Error, for controller: BrowserWindowController) {
        presentNotesContextError(error.localizedDescription, for: controller)
    }

    private func presentNotesContextError(_ message: String, for controller: BrowserWindowController) {
        controller.showToast("无法插入备忘录：" + message, actionTitle: "重试", action: { [weak self] in self?.insertNotesContextAction(nil) }, duration: 12)
    }
}
