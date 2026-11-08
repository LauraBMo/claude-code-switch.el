;;; claude-code-switch-test.el --- Tests for claude-code-switch -*- lexical-binding: t; -*-

;; Copyright (C) 2026 LauraBMo

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run with:
;;   emacs -Q --batch -L . -L PATH/TO/claude-code-ide -l claude-code-switch-test.el \
;;         -f ert-run-tests-batch-and-exit
;; Transcripts are fixtures built in a temporary projects directory.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'claude-code-switch)

(defvar claude-code-switch-test--root nil)

(defmacro claude-code-switch-test--with-projects (&rest body)
  "Run BODY with `claude-code-switch-projects-directory' in a fresh temp dir."
  (declare (indent 0))
  `(let* ((claude-code-switch-test--root (make-temp-file "ccs-test" t))
          (claude-code-switch-projects-directory claude-code-switch-test--root))
     (unwind-protect (progn ,@body)
       (delete-directory claude-code-switch-test--root t))))

(defun claude-code-switch-test--transcript (id lines &optional age)
  "Write transcript ID for project /work/proj holding LINES, AGE seconds old."
  (let* ((dir (expand-file-name "-work-proj" claude-code-switch-test--root))
         (file (expand-file-name (concat id ".jsonl") dir)))
    (make-directory dir t)
    (with-temp-file file (insert (mapconcat #'identity lines "\n") "\n"))
    (set-file-times file (time-subtract nil (or age 0)))
    file))

(defconst claude-code-switch-test--ds
  "{\"message\":{\"model\":\"deepseek-v4-pro\"}}")
(defconst claude-code-switch-test--cl
  "{\"message\":{\"model\":\"claude-sonnet-5-5\"}}")

;;; Provider and title

(ert-deftest claude-code-switch-test-provider-from-model-prefix ()
  (claude-code-switch-test--with-projects
    (should (equal "deepseek"
                   (claude-code-switch--transcript-provider
                    (claude-code-switch-test--transcript
                     "a" (list claude-code-switch-test--ds)))))
    (should (equal "claude"
                   (claude-code-switch--transcript-provider
                    (claude-code-switch-test--transcript
                     "b" (list claude-code-switch-test--cl)))))))

(ert-deftest claude-code-switch-test-provider-unknown-model-is-nil ()
  (claude-code-switch-test--with-projects
    (should-not (claude-code-switch--transcript-provider
                 (claude-code-switch-test--transcript
                  "a" '("{\"message\":{\"model\":\"<synthetic>\"}}"))))))

(ert-deftest claude-code-switch-test-provider-reads-the-tail ()
  "A model named only in the last bytes of a transcript larger than the tail."
  (claude-code-switch-test--with-projects
    (let ((junk (make-string (* 2 claude-code-switch--tail-bytes) ?x)))
      (should (equal "deepseek"
                     (claude-code-switch--transcript-provider
                      (claude-code-switch-test--transcript
                       "a" (list junk claude-code-switch-test--ds))))))))

(ert-deftest claude-code-switch-test-provider-last-model-wins ()
  (claude-code-switch-test--with-projects
    (should (equal "claude"
                   (claude-code-switch--transcript-provider
                    (claude-code-switch-test--transcript
                     "a" (list claude-code-switch-test--ds
                               claude-code-switch-test--cl)))))))

(ert-deftest claude-code-switch-test-title-prefers-ai-title-and-decodes ()
  (claude-code-switch-test--with-projects
    (should (equal "Fix \"quotes\" é"
                   (claude-code-switch--transcript-title
                    (claude-code-switch-test--transcript
                     "a" '("{\"lastPrompt\":\"the prompt\"}"
                           "{\"aiTitle\":\"Fix \\\"quotes\\\" \\u00e9\"}")))))))

(ert-deftest claude-code-switch-test-title-falls-back-to-last-prompt ()
  (claude-code-switch-test--with-projects
    (should (equal "the prompt"
                   (claude-code-switch--transcript-title
                    (claude-code-switch-test--transcript
                     "a" '("{\"lastPrompt\":\"the prompt\"}")))))
    (should-not (claude-code-switch--transcript-title
                 (claude-code-switch-test--transcript "b" '("{}"))))))

;;; Listing

(ert-deftest claude-code-switch-test-sessions-newest-first-and-skip-empty ()
  (claude-code-switch-test--with-projects
    (claude-code-switch-test--transcript
     "old-session-id" (list claude-code-switch-test--ds "{\"aiTitle\":\"Old\"}") 5000)
    (claude-code-switch-test--transcript
     "new-session-id" (list claude-code-switch-test--cl "{\"aiTitle\":\"New\"}") 10)
    (claude-code-switch-test--transcript "empty-session-id" '("{}") 1)
    (should (equal '(("new-session-id" "claude" "New")
                     ("old-session-id" "deepseek" "Old"))
                   (mapcar (lambda (s) (list (nth 0 s) (nth 2 s) (nth 3 s)))
                           (claude-code-switch--sessions "/work/proj"))))))

(ert-deftest claude-code-switch-test-session-row ()
  (let ((row (claude-code-switch--session-row
              (list "0123456789abcdef" (encode-time 0 30 15 8 11 2026)
                    "deepseek" "First line\nsecond"))))
    (should (string-match-p "\\`\\[ds\\] 2026-11-08 15:30  First line second  01234567\\'"
                            row))))

(ert-deftest claude-code-switch-test-session-row-unknown-provider ()
  (should (string-prefix-p "[??] " (claude-code-switch--session-row
                                    (list "abcdefgh" (current-time) nil "t")))))

;;; Choosing

(defmacro claude-code-switch-test--answering (answers &rest body)
  "Run BODY with `completing-read' returning ANSWERS in turn."
  (declare (indent 1))
  `(let ((queue ,answers))
     (cl-letf (((symbol-function 'completing-read)
                (lambda (&rest _) (pop queue))))
       ,@body)))

(ert-deftest claude-code-switch-test-read-provider-continue ()
  (claude-code-switch-test--answering '("Continue with deepseek")
    (should (equal "deepseek" (claude-code-switch--read-provider "deepseek")))))

(ert-deftest claude-code-switch-test-read-provider-switch ()
  (claude-code-switch-test--answering '("Switch to claude")
    (should (equal "claude" (claude-code-switch--read-provider "deepseek")))))

(ert-deftest claude-code-switch-test-read-provider-unknown-asks-outright ()
  (claude-code-switch-test--answering '("deepseek")
    (cl-letf (((symbol-function 'claude-code-switch--default-provider)
               (lambda () "claude")))
      (should (equal "deepseek" (claude-code-switch--read-provider nil))))))

(ert-deftest claude-code-switch-test-cli-missing-is-a-user-error ()
  (let ((claude-code-switch-providers '(("x" :command "no-such-launcher-xyz"))))
    (should-error (claude-code-switch--cli "x") :type 'user-error)))

;;; Resume

(ert-deftest claude-code-switch-test-resume-passes-id-and-launcher ()
  "The picked id reaches the CLI as `-r ID' on the switched provider's launcher."
  (claude-code-switch-test--with-projects
    (claude-code-switch-test--transcript
     "abcdef12-session" (list claude-code-switch-test--ds "{\"aiTitle\":\"T\"}"))
    (let (seen)
      (cl-letf (((symbol-function 'claude-code-ide--get-working-directory)
                 (lambda () "/work/proj"))
                ((symbol-function 'executable-find)
                 (lambda (command) (concat "/bin/" command)))
                ((symbol-function 'claude-code-ide--start-session)
                 (lambda (&rest args)
                   (setq seen (list claude-code-ide-cli-path
                                    claude-code-ide-cli-extra-flags args))))
                ((symbol-function 'completing-read)
                 (lambda (prompt &rest _)
                   (if (string-prefix-p "Resume session" prompt)
                       (claude-code-switch--session-row
                        (car (claude-code-switch--sessions "/work/proj")))
                     "Switch to claude"))))
        (let ((claude-code-ide-cli-extra-flags "--foo"))
          (claude-code-switch--resume)))
      (should (equal '("/bin/claude-cl" "--foo -r abcdef12-session" nil) seen)))))

;;; Mode

(ert-deftest claude-code-switch-test-mode-adds-and-removes-advice ()
  (unwind-protect
      (progn
        (claude-code-switch-mode 1)
        (should (advice-member-p #'claude-code-switch--new 'claude-code-ide))
        (should (advice-member-p #'claude-code-switch--continue
                                 'claude-code-ide-continue))
        (should (advice-member-p #'claude-code-switch--resume
                                 'claude-code-ide-resume))
        (claude-code-switch-mode -1)
        (should-not (advice-member-p #'claude-code-switch--new 'claude-code-ide))
        (should-not (advice-member-p #'claude-code-switch--resume
                                     'claude-code-ide-resume)))
    (claude-code-switch-mode -1)))

(provide 'claude-code-switch-test)
;;; claude-code-switch-test.el ends here
