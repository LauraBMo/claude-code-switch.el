;;; claude-code-switch.el --- Pick Claude Code's provider per session -*- lexical-binding: t; -*-

;; Copyright (C) 2026 LauraBMo

;; Author: LauraBMo
;; Maintainer: LauraBMo <laurea987@gmail.com>
;; URL: https://github.com/LauraBMo/claude-code-switch.el
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (claude-code-ide "0.3.0"))
;; Keywords: tools, convenience
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;;; Commentary:

;; The Claude Code CLI reads its provider from environment variables that are
;; fixed for the life of the process, so one machine that talks to both the
;; Claude subscription and an Anthropic-compatible endpoint (DeepSeek, z.ai, a
;; proxy) needs a different launcher per session.  This package teaches
;; `claude-code-ide' to pick one.
;;
;;   - `claude-code-ide' asks which provider to start.
;;   - `claude-code-ide-continue' keeps the provider of the conversation it
;;     attaches to.
;;   - `claude-code-ide-resume' lists the sessions of BOTH providers, then
;;     lets you continue the picked one or switch it to the other provider.
;;
;; A provider is a launcher command you supply (see
;; `claude-code-switch-providers'), usually a two-line wrapper script that
;; exports or unsets the `ANTHROPIC_*' variables and execs `claude'.
;;
;; Enable with `claude-code-switch-mode'.

;;; Code:

(require 'subr-x)
(require 'pcase)
(require 'seq)
(require 'claude-code-ide)

(declare-function claude-code-ide--get-working-directory "claude-code-ide")
(declare-function claude-code-ide--start-session "claude-code-ide")
(defvar claude-code-ide-cli-path)
(defvar claude-code-ide-cli-extra-flags)

(defgroup claude-code-switch nil
  "Pick Claude Code's provider per session."
  :group 'tools
  :prefix "claude-code-switch-")

(defcustom claude-code-switch-providers
  '(("claude"   :command "claude-cl" :model-prefix "claude"   :tag "cl")
    ("deepseek" :command "claude-ds" :model-prefix "deepseek" :tag "ds"))
  "Providers Claude Code can run on.
Each element is (NAME . PLIST).  The plist keys are:
  :command       launcher executable, found with `executable-find'
  :model-prefix  prefix of the model names this provider serves; used to tell
                 which provider a past transcript ran on
  :tag           short label shown in the session list"
  :type '(alist :key-type (string :tag "Name")
                :value-type (plist :options ((:command string)
                                             (:model-prefix string)
                                             (:tag string))))
  :group 'claude-code-switch)

(defcustom claude-code-switch-projects-directory "~/.claude/projects/"
  "Directory where Claude Code keeps one transcript folder per project."
  :type 'directory
  :group 'claude-code-switch)

(defcustom claude-code-switch-default-provider nil
  "Provider offered when nothing else says which one is likely.
A name from `claude-code-switch-providers'; nil means the first of them."
  :type '(choice (const :tag "First provider" nil) string)
  :group 'claude-code-switch)

(defvar claude-code-switch--last-provider nil
  "Provider chosen for the most recent launch.")

(defun claude-code-switch--names ()
  "Return the provider names."
  (mapcar #'car claude-code-switch-providers))

(defun claude-code-switch--prop (provider key)
  "Return KEY of PROVIDER's entry in `claude-code-switch-providers'."
  (plist-get (cdr (assoc provider claude-code-switch-providers)) key))

(defun claude-code-switch--cli (provider)
  "Return the launcher executable of PROVIDER, or signal a `user-error'."
  (let ((command (claude-code-switch--prop provider :command)))
    (or (and command (executable-find command))
        (user-error "Launcher %S of provider %S not found in `exec-path'"
                    command provider))))

(defcustom claude-code-switch-tail-bytes 262144
  "How many bytes at the end of a transcript are searched.
The model and the title are sought there; transcripts reach several MiB."
  :type 'natnum
  :group 'claude-code-switch)

(defun claude-code-switch--transcripts (dir)
  "Return DIR's Claude Code transcripts, newest first.
Claude Code names project directories by replacing every non-alphanumeric
character in the project path with a dash."
  (let* ((slug (replace-regexp-in-string
                "[^[:alnum:]]" "-"
                (directory-file-name (expand-file-name dir))))
         (project-dir (expand-file-name
                       slug claude-code-switch-projects-directory)))
    (when (file-directory-p project-dir)
      (sort (directory-files project-dir t "\\.jsonl\\'")
            (lambda (a b)
              (time-less-p
               (file-attribute-modification-time (file-attributes b))
               (file-attribute-modification-time (file-attributes a))))))))

(defun claude-code-switch--tail-search (file regexp)
  "Return group 1 of the last match of REGEXP in the tail of FILE, or nil."
  (with-temp-buffer
    (let ((size (file-attribute-size (file-attributes file))))
      (insert-file-contents
       file nil (max 0 (- size claude-code-switch-tail-bytes)) size))
    (goto-char (point-max))
    (when (re-search-backward regexp nil t)
      (match-string 1))))

(defun claude-code-switch--transcript-provider (file)
  "Return the name of the provider transcript FILE ran on, or nil."
  (when-let* ((model (claude-code-switch--tail-search
                      file "\"model\":\"\\([^\"]+\\)\"")))
    (car (seq-find (lambda (entry)
                     (let ((prefix (plist-get (cdr entry) :model-prefix)))
                       (and prefix (string-prefix-p prefix model))))
                   claude-code-switch-providers))))

(defun claude-code-switch--transcript-title (file)
  "Return the title of transcript FILE: Claude Code's AI title or last prompt."
  (let ((json (or (claude-code-switch--tail-search
                   file "\"aiTitle\":\\(\"\\(?:[^\"\\]\\|\\\\.\\)*\"\\)")
                  (claude-code-switch--tail-search
                   file "\"lastPrompt\":\\(\"\\(?:[^\"\\]\\|\\\\.\\)*\"\\)"))))
    (and json (json-parse-string json))))

(defun claude-code-switch--default-provider ()
  "Provider of the working directory's newest transcript, else a fallback."
  (or (when-let* ((file (car (claude-code-switch--transcripts
                              (claude-code-ide--get-working-directory)))))
        (claude-code-switch--transcript-provider file))
      claude-code-switch--last-provider
      claude-code-switch-default-provider
      (car (claude-code-switch--names))))

(defun claude-code-switch--new (orig &rest args)
  "Ask for a provider, then call ORIG (`claude-code-ide') with ARGS.
ORIG runs on the launcher of the provider chosen."
  (let* ((provider (completing-read "Claude Code provider: "
                                    (claude-code-switch--names) nil t nil nil
                                    (claude-code-switch--default-provider)))
         (claude-code-ide-cli-path (claude-code-switch--cli provider)))
    (setq claude-code-switch--last-provider provider)
    (apply orig args)))

(defun claude-code-switch--continue (orig &rest args)
  "Call ORIG (`claude-code-ide-continue') with ARGS.
ORIG runs on the launcher of the conversation it attaches to, the newest of
the directory, so the provider is not asked."
  (let* ((provider (claude-code-switch--default-provider))
         (claude-code-ide-cli-path (claude-code-switch--cli provider)))
    (setq claude-code-switch--last-provider provider)
    (apply orig args)))

(defun claude-code-switch--sessions (dir)
  "Return DIR's resumable sessions, newest first, as (ID TIME PROVIDER TITLE)."
  (delq nil
        (mapcar (lambda (file)
                  (let ((provider
                         (claude-code-switch--transcript-provider file))
                        (title (claude-code-switch--transcript-title file)))
                    (when (or provider title)
                      (list (file-name-base file)
                            (file-attribute-modification-time
                             (file-attributes file))
                            provider
                            (or title "(untitled)")))))
                (claude-code-switch--transcripts dir))))

(defun claude-code-switch--session-row (session)
  "Return the completion row of SESSION, an element of `--sessions'."
  (pcase-let ((`(,id ,time ,provider ,title) session))
    (format "[%s] %s  %s  %s"
            (or (claude-code-switch--prop provider :tag) "??")
            (format-time-string "%Y-%m-%d %H:%M" time)
            (truncate-string-to-width
             (replace-regexp-in-string "\n" " " title) 70 nil nil "…")
            (substring id 0 (min 8 (length id))))))

(defun claude-code-switch--read-provider (current)
  "Ask whether to keep CURRENT, the session's provider, or switch.
When CURRENT is nil (no model recorded) ask for the provider outright."
  (let ((names (claude-code-switch--names)))
    (if (null current)
        (completing-read "Resume under provider: " names nil t nil nil
                         (claude-code-switch--default-provider))
      (let* ((keep (format "Continue with %s" current))
             (choices (cons (cons keep current)
                            (mapcar (lambda (name)
                                      (cons (format "Switch to %s" name) name))
                                    (delete current names)))))
        (cdr (assoc (completing-read "Resume as: " choices nil t nil nil keep)
                    choices))))))

(defun claude-code-switch--resume (&rest _)
  "Resume a session of any provider, optionally under another one.
Replaces `claude-code-ide-resume': the sessions of every provider are listed
newest first, and the session is opened with `claude -r ID', so Claude Code's
own picker never appears."
  (interactive)
  (let* ((sessions (or (claude-code-switch--sessions
                        (claude-code-ide--get-working-directory))
                       (user-error "No Claude Code sessions in this directory")))
         (rows (mapcar (lambda (session)
                         (cons (claude-code-switch--session-row session) session))
                       sessions))
         (row (completing-read
               "Resume session: "
               (lambda (string pred action)
                 (if (eq action 'metadata)
                     '(metadata (display-sort-function . identity))
                   (complete-with-action action rows string pred)))
               nil t))
         (session (cdr (assoc row rows)))
         (provider (claude-code-switch--read-provider (nth 2 session)))
         (claude-code-ide-cli-path (claude-code-switch--cli provider))
         (claude-code-ide-cli-extra-flags
          (string-trim (concat claude-code-ide-cli-extra-flags
                               " -r " (car session)))))
    (setq claude-code-switch--last-provider provider)
    (claude-code-ide--start-session)))

;;;###autoload
(define-minor-mode claude-code-switch-mode
  "Pick Claude Code's provider when starting, continuing or resuming a session."
  :global t
  :group 'claude-code-switch
  (if claude-code-switch-mode
      (progn
        (advice-add 'claude-code-ide          :around   #'claude-code-switch--new)
        (advice-add 'claude-code-ide-continue :around   #'claude-code-switch--continue)
        (advice-add 'claude-code-ide-resume   :override #'claude-code-switch--resume))
    (advice-remove 'claude-code-ide          #'claude-code-switch--new)
    (advice-remove 'claude-code-ide-continue #'claude-code-switch--continue)
    (advice-remove 'claude-code-ide-resume   #'claude-code-switch--resume)))

(provide 'claude-code-switch)
;;; claude-code-switch.el ends here
