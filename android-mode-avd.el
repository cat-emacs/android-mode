;;; android-mode-avd.el --- Manage Android Virtual Devices -*- lexical-binding: t; -*-

;; Copyright (C) 2009-2018 R.W. van 't Veer
;; Copyright (C) 2025 Gemini (Code optimizations and warning fixes)

;; Author: R.W. van 't Veer
;; Keywords: tools processes
;; Package-Requires: ((emacs "28.1") (transient "0.3.0"))
;; URL: https://github.com/cat-emacs/android-mode

;; This program is free software; you can redistribute it and/or
;; modify it under the terms of the GNU General Public License
;; as published by the Free Software Foundation; either version 3
;; of the License, or (at your option) any later version.

;;; Commentary:

;; Provides a Transient interface for creating and managing Android
;; Virtual Devices.  This library can be used outside an Android project,
;; provided the Android SDK location or Android CLI is configured through
;; `android-mode'.

;;; Code:

(require 'comint)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'android-mode)

(defcustom android-avd-backend 'auto
  "Backend used to manage Android Virtual Devices and system images.
When set to `auto', prefer `android-cli' when available and fall back to
`avdmanager' and `sdkmanager'.
When set to `android-cli', always use the `android' CLI.
When set to `avdmanager', use `avdmanager', `sdkmanager', and `emulator'."
  :type '(choice (const :tag "Auto (prefer android-cli)" auto)
                 (const :tag "Android CLI (android)" android-cli)
                 (const :tag "Legacy SDK tools (avdmanager)" avdmanager))
  :group 'android)

(defcustom android-avd-cli-program "android"
  "Executable name or path for the Android CLI (`android')."
  :type 'string
  :group 'android)

(defvar android-avd--exclusive-processes nil
  "Symbols identifying emulator processes started by android-mode.")

(defun android-avd--clean-output (output)
  "Normalize carriage returns in command OUTPUT."
  (string-replace "\r" "" (string-replace "\r\n" "\n" output)))

(defun android-avd--parse-lines (output)
  "Return distinct non-empty trimmed lines from command OUTPUT."
  (delete-dups
   (seq-filter
    (lambda (line) (not (string-empty-p line)))
    (mapcar #'string-trim
            (split-string (android-avd--clean-output output) "\n" t)))))

(defun android-avd--run-command (program &rest args)
  "Run PROGRAM with ARGS and return its exit status and output."
  (with-temp-buffer
    (let ((status (apply #'call-process program nil (current-buffer) nil args)))
      (cons status (buffer-string)))))

(defun android-avd--run-tool (name &rest args)
  "Run SDK tool NAME with ARGS and return its exit status and output."
  (apply #'android-avd--run-command (android-tool-path name) args))

(defun android-avd--run-adb (&rest args)
  "Run adb with ARGS and return its exit status and output."
  (or (ignore-errors (apply #'android-avd--run-tool "adb" args))
      (if-let* ((adb (or (and (fboundp 'adb-executable)
                              (ignore-errors (adb-executable)))
                         (executable-find "adb"))))
          (apply #'android-avd--run-command adb args)
        (error "Can't find adb executable"))))

(defun android-avd--cli-program ()
  "Return the Android CLI executable path, or nil when unavailable."
  (or (and (stringp android-avd-cli-program)
           (not (string-empty-p android-avd-cli-program))
           (executable-find android-avd-cli-program))
      (ignore-errors (android-tool-path "android"))))

(defun android-avd--require-cli-program ()
  "Return the Android CLI executable path or signal an error."
  (or (android-avd--cli-program)
      (error "Can't find Android CLI executable: %s"
             android-avd-cli-program)))

(defun android-avd--effective-backend ()
  "Return the active AVD backend symbol (`android-cli' or `avdmanager')."
  (pcase android-avd-backend
    ('android-cli 'android-cli)
    ('avdmanager 'avdmanager)
    (_ (if (android-avd--cli-program) 'android-cli 'avdmanager))))

(defun android-avd--use-cli-p ()
  "Return non-nil when AVD operations should use `android-cli'."
  (eq (android-avd--effective-backend) 'android-cli))

(defun android-avd--cli-sdk-args ()
  "Return `--sdk' arguments for Android CLI when SDK differs from ANDROID_HOME."
  (let ((sdk-dir (ignore-errors (android-local-sdk-dir)))
        (env-sdk (getenv "ANDROID_HOME")))
    (when (and sdk-dir
               (not (string-empty-p sdk-dir))
               (not (equal sdk-dir env-sdk)))
      (list (format "--sdk=%s" sdk-dir)))))

(defun android-avd--cli-command (&rest args)
  "Build an Android CLI command list with ARGS."
  (cons (android-avd--require-cli-program)
        (append (android-avd--cli-sdk-args) args)))

(defun android-avd--run-cli (&rest args)
  "Run Android CLI with ARGS and return its exit status and output."
  (apply #'android-avd--run-command (apply #'android-avd--cli-command args)))

(defun android-avd--run-tool-with-input (input name &rest args)
  "Run SDK tool NAME with ARGS, sending it INPUT on standard input."
  (let ((input-file (make-temp-file "android-mode-avd-input")))
    (unwind-protect
        (progn
          (with-temp-file input-file
            (insert input))
          (with-temp-buffer
            (let ((status (apply #'call-process (android-tool-path name)
                                 input-file (current-buffer) nil args)))
              (cons status (buffer-string)))))
      (delete-file input-file))))

(defun android-avd--start-exclusive-command (name command &rest args)
  "Run COMMAND named NAME with ARGS unless it is already running."
  (let ((process-symbol (intern name)))
    (unless (memq process-symbol android-avd--exclusive-processes)
      (let* ((full-command
              (format "%s %s"
                      (shell-quote-argument command)
                      (mapconcat #'shell-quote-argument args " ")))
             (process (start-process-shell-command name name full-command)))
        (set-process-sentinel
         process
         (lambda (proc _event)
           (when (memq (process-status proc) '(exit signal))
             (setq android-avd--exclusive-processes
                   (delq (intern (process-name proc))
                         android-avd--exclusive-processes))
             (unless (zerop (process-exit-status proc))
               (android--log "%s exited with status %d"
                             (process-name proc)
                             (process-exit-status proc))))))
        (push process-symbol android-avd--exclusive-processes)
        process))))

(defun android-avd--start-comint-command
    (command buffer-name process-name success-message failure-message
             &optional callback)
  "Run COMMAND asynchronously in comint buffer BUFFER-NAME as PROCESS-NAME.
Log SUCCESS-MESSAGE and invoke CALLBACK on exit 0, or display the buffer
and log FAILURE-MESSAGE on failure."
  (let ((buffer (get-buffer-create buffer-name)))
    (when (get-buffer-process buffer)
      (user-error "A command is already running in %s" buffer-name))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "$ " (mapconcat #'shell-quote-argument command " ") "\n\n"))
      (comint-mode))
    (apply #'make-comint-in-buffer
           process-name buffer (car command) nil (cdr command))
    (let ((process (get-buffer-process buffer)))
      (set-process-query-on-exit-flag process nil)
      (set-process-sentinel
       process
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (if (zerop (process-exit-status proc))
               (progn
                 (message "%s" success-message)
                 (when callback
                   (funcall callback)))
             (pop-to-buffer (process-buffer proc))
             (message "%s" failure-message)))))
      (display-buffer buffer)
      process)))

(defun android-avd--normalize-system-image-package (package)
  "Return canonical semicolon-separated name for system image PACKAGE."
  (if (string-prefix-p "system-images/" package)
      (string-replace "/" ";" package)
    package))

(defun android-avd--android-cli-system-image-package (package)
  "Return slash-separated Android CLI name for system image PACKAGE."
  (string-replace ";" "/" package))

(defun android-avd--parse-system-image-inventory (output)
  "Return installed and available system images parsed from SDK OUTPUT."
  (let ((case-fold-search t)
        section
        installed
        available)
    (dolist (line (split-string (android-avd--clean-output output) "\n" t))
      (cond
       ((string-match-p "^[[:space:]]*installed packages:" line)
        (setq section 'installed))
       ((string-match-p "^[[:space:]]*available packages:" line)
        (setq section 'available))
       ((string-match-p "^[[:space:]]*available updates:" line)
        (setq section nil))
       ((and section
             (string-match
              "^[[:space:]]*\\(system-images\\(?:;\\|/\\)[^|[:space:]]+\\)"
              line))
        (let ((package
               (android-avd--normalize-system-image-package
                (match-string 1 line))))
          (if (eq section 'installed)
              (push package installed)
            (push package available))))))
    (setq installed (delete-dups (nreverse installed))
          available (delete-dups (nreverse available)))
    (list :installed installed
          :available (seq-difference available installed #'string=))))

(defun android-avd--parse-device-profiles (output)
  "Return device profile ids parsed from AVDMANAGER OUTPUT."
  (delete-dups
   (delq nil
         (mapcar
          (lambda (line)
            (cond
             ((string-match
               "^[[:space:]]*id:[[:space:]]*[^[:space:]]+[[:space:]]+or[[:space:]]*\"?\\([^\"]+\\)\"?"
               line)
              (match-string 1 line))
             ((string-match
               "^[[:space:]]*id:[[:space:]]*\"?\\([^\"[:space:]]+\\)\"?"
               line)
              (match-string 1 line))))
          (split-string (android-avd--clean-output output) "\n" t)))))

(defun android-avd--system-image-list-result ()
  "Return the result of listing installed and available system images."
  (pcase android-avd-backend
    ('android-cli
     (android-avd--run-cli "sdk" "list" "--all" "system-images*"))
    ('avdmanager
     (android-avd--run-tool "sdkmanager" "--list"))
    (_
     (or (and (android-avd--cli-program)
              (let ((result
                     (android-avd--run-cli
                      "sdk" "list" "--all" "system-images*")))
                (and (zerop (car result)) result)))
         (android-avd--run-tool "sdkmanager" "--list")))))

(defun android-avd--system-image-inventory ()
  "Return a plist of installed and available Android system images."
  (let* ((result (android-avd--system-image-list-result))
         (status (car result)))
    (unless (zerop status)
      (error "Unable to list Android system images:\n%s" (cdr result)))
    (android-avd--parse-system-image-inventory (cdr result))))

(defun android-avd--device-profiles ()
  "Return Android device profile ids known to AVDMANAGER."
  (let* ((result (android-avd--run-tool "avdmanager" "list" "device"))
         (status (car result)))
    (when (zerop status)
      (android-avd--parse-device-profiles (cdr result)))))

(defun android-avd--cli-device-profiles ()
  "Return device profile names known to Android CLI."
  (let* ((result (android-avd--run-cli "emulator" "create" "--list-profiles"))
         (status (car result)))
    (when (zerop status)
      (android-avd--parse-lines (cdr result)))))

(defun android-list-avd ()
  "Return names of Android Virtual Devices installed on the local machine."
  (let* ((result (if (android-avd--use-cli-p)
                     (android-avd--run-cli "emulator" "list")
                   (android-avd--run-tool "emulator" "-list-avds")))
         (status (car result))
         (avds (android-avd--parse-lines (cdr result))))
    (if (and (zerop status) avds)
        avds
      (error "No Android Virtual Devices found"))))

(defun android-avd--read-name (&optional prompt)
  "Prompt for an installed AVD name with optional PROMPT."
  (completing-read (or prompt "Android Virtual Device: ")
                   (android-list-avd) nil t))

(defun android-avd--running-emulators ()
  "Return serial numbers of running Android emulators."
  (let* ((result (android-avd--run-adb "devices"))
         (status (car result))
         emulators)
    (when (zerop status)
      (dolist (line (split-string (android-avd--clean-output (cdr result)) "\n" t))
        (when (string-match "^\\(emulator-[0-9]+\\)[ \t]+device$" line)
          (push (match-string 1 line) emulators))))
    (nreverse emulators)))

(defun android-avd--read-running-emulator ()
  "Prompt for a running emulator serial, or return the only one."
  (let ((emulators (android-avd--running-emulators)))
    (cond
     ((null emulators) (error "No Android emulators are running"))
     ((= (length emulators) 1) (car emulators))
     (t (completing-read "Running emulator: " emulators nil t)))))

(defun android-avd--display-output (title output)
  "Display command OUTPUT in a read-only buffer named TITLE."
  (let ((buffer (get-buffer-create title)))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (android-avd--clean-output output)))
      (special-mode))
    (pop-to-buffer buffer)))

(defun android-avd--system-image-candidates (inventory)
  "Return completion candidates for system image INVENTORY."
  (append
   (mapcar (lambda (package)
             (cons (format "[installed] %s" package)
                   (cons package t)))
           (plist-get inventory :installed))
   (mapcar (lambda (package)
             (cons (format "[download]  %s" package)
                   (cons package nil)))
           (plist-get inventory :available))))

(defun android-avd--read-system-image ()
  "Prompt for a system image and return (PACKAGE . INSTALLED-P)."
  (let* ((inventory (android-avd--system-image-inventory))
         (candidates (android-avd--system-image-candidates inventory)))
    (unless candidates
      (error "No Android system images are available"))
    (cdr (assoc (completing-read "System image: "
                                 (mapcar #'car candidates) nil t)
                candidates))))

(defun android-avd--sdk-install-command (package)
  "Return a command list that installs system image PACKAGE."
  (if (android-avd--use-cli-p)
      (android-avd--cli-command
       "sdk" "install"
       (android-avd--android-cli-system-image-package package))
    (list (android-tool-path "sdkmanager") package)))

(defun android-avd--cli-create-command (&optional profile)
  "Return an Android CLI command list to create an AVD for PROFILE."
  (apply #'android-avd--cli-command
         (append '("emulator" "create")
                 (and profile
                      (not (string-empty-p profile))
                      (list profile)))))

(defun android-avd--start-command (avd &optional args)
  "Return a command list to start AVD with optional transient ARGS."
  (if (android-avd--use-cli-p)
      (let ((flags (seq-filter
                    (lambda (arg)
                      (member arg '("--cold" "--headless")))
                    args)))
        (apply #'android-avd--cli-command
               (append '("emulator" "start") flags (list avd))))
    (list (android-tool-path "emulator") "-avd" avd)))

(defun android-avd--start-system-image-install (package callback)
  "Install system image PACKAGE asynchronously, then call CALLBACK."
  (android-avd--start-comint-command
   (android-avd--sdk-install-command package)
   "*android-system-image-install*"
   (format "android-system-image-%s" (substring (md5 package) 0 8))
   (format "Installed Android system image %s" package)
   (format "Failed to install Android system image %s" package)
   callback))

(defun android-avd--start-cli-create (&optional profile callback)
  "Create an AVD for PROFILE asynchronously via Android CLI, then call CALLBACK."
  (let ((label (if (and profile (not (string-empty-p profile)))
                   profile
                 "default")))
    (android-avd--start-comint-command
     (android-avd--cli-create-command profile)
     "*android-avd-create*"
     "android-avd-create"
     (format "Created Android Virtual Device (%s)" label)
     (format "Failed to create Android Virtual Device (%s)" label)
     callback)))

(defun android-avd--confirm-system-image-install (package callback)
  "Confirm installation of system image PACKAGE, then call CALLBACK."
  (when (yes-or-no-p (format "Download system image %s? " package))
    (android-avd--start-system-image-install package callback)))

(defun android-avd-install-system-image (&optional package callback)
  "Download and install system image PACKAGE, then call CALLBACK.
Interactively, prompt for an image that is not installed."
  (interactive)
  (let* ((inventory (android-avd--system-image-inventory))
         (installed (plist-get inventory :installed))
         (available (plist-get inventory :available))
         (package
          (or package
              (and available
                   (completing-read "Download system image: "
                                    available nil t)))))
    (unless package
      (user-error "No downloadable Android system images found"))
    (if (member package installed)
        (progn
          (message "Android system image is already installed: %s" package)
          (when callback
            (funcall callback)))
      (unless (member package available)
        (user-error "Android system image is not available: %s" package))
      (android-avd--confirm-system-image-install package callback))))

(defun android-avd--create-device (name package device)
  "Create AVD NAME using system image PACKAGE and hardware DEVICE."
  (let* ((args (append '("create" "avd" "--name")
                       (list name "--package" package "--force")
                       (and (not (string-empty-p device))
                            (list "--device" device))))
         (result
          (apply #'android-avd--run-tool-with-input
                 "no\n" "avdmanager" args))
         (status (car result))
         (output (cdr result)))
    (if (zerop status)
        (progn
          (android--log "created Android Virtual Device %s" name)
          (message "%s" (string-trim output)))
      (error "Unable to create AVD %s:\n%s" name output))))

;;;###autoload
(defun android-avd-select-backend (backend)
  "Switch `android-avd-backend' to BACKEND."
  (interactive
   (list (intern
          (completing-read
           (format "AVD backend (current %s): " android-avd-backend)
           '("auto" "android-cli" "avdmanager")
           nil t))))
  (unless (memq backend '(auto android-cli avdmanager))
    (user-error "Unsupported AVD backend: %s" backend))
  (setq android-avd-backend backend)
  (message "Android AVD backend set to %s (active: %s)"
           android-avd-backend (android-avd--effective-backend)))

;;;###autoload
(defun android-avd-start (&optional args)
  "Launch an Android emulator with optional ARGS."
  (interactive
   (list (when (eq transient-current-command 'android-avd)
           (transient-args 'android-avd))))
  (let* ((avd (or (and (not (string-blank-p android-mode-avd))
                       android-mode-avd)
                  (android-avd--read-name)))
         (command (android-avd--start-command avd args)))
    (android--log "starting emulator %s" avd)
    (unless (apply #'android-avd--start-exclusive-command
                   (format "*android-emulator-%s*" avd)
                   (car command)
                   (cdr command))
      (android--log "emulator for %s is already running or being started" avd))))

(defun android-avd-list ()
  "List configured Android Virtual Devices in a help buffer."
  (interactive)
  (let* ((use-cli (android-avd--use-cli-p))
         (result (if use-cli
                     (android-avd--run-cli "emulator" "list" "--long")
                   (android-avd--run-tool "avdmanager" "list" "avd")))
         (status (car result))
         (output (android-avd--clean-output (cdr result))))
    (if (zerop status)
        (android-avd--display-output
         "*android-avds*"
         (if (string-blank-p output)
             "No Android Virtual Devices found.\n"
           output))
      (error "Unable to list Android Virtual Devices:\n%s" output))))

(defun android-avd-create ()
  "Create an Android Virtual Device, downloading its system image if needed."
  (interactive)
  (if (android-avd--use-cli-p)
      (let* ((profiles (android-avd--cli-device-profiles))
             (default (if (member "medium_phone" profiles)
                          "medium_phone"
                        (car profiles)))
             (profile
              (completing-read
               (if default
                   (format "Device profile (default %s): " default)
                 "Device profile (optional): ")
               profiles nil (and profiles t) nil nil default)))
        (android-avd--start-cli-create profile))
    (let ((name (read-string "New AVD name: ")))
      (when (string-empty-p name)
        (user-error "AVD name cannot be empty"))
      (let* ((image (android-avd--read-system-image))
             (package (car image))
             (installed (cdr image))
             (devices (android-avd--device-profiles))
             (device (and devices
                          (completing-read "Device profile (optional): "
                                           devices nil nil))))
        (if installed
            (android-avd--create-device name package device)
          (android-avd--confirm-system-image-install
           package
           (lambda ()
             (android-avd--create-device name package device))))))))

(defun android-avd-delete (&optional force)
  "Delete an Android Virtual Device.
With prefix argument FORCE, pass `--force' when using `android-cli'."
  (interactive "P")
  (let ((name (android-avd--read-name "Delete Android Virtual Device: ")))
    (when (yes-or-no-p (format "Delete AVD %s? " name))
      (let* ((result
              (if (android-avd--use-cli-p)
                  (apply #'android-avd--run-cli
                         (append '("emulator" "remove")
                                 (and force '("--force"))
                                 (list name)))
                (android-avd--run-tool
                 "avdmanager" "delete" "avd" "--name" name)))
             (status (car result)))
        (if (zerop status)
            (message "Deleted AVD %s" name)
          (error "Unable to delete AVD %s:\n%s" name (cdr result)))))))

(defun android-avd-stop ()
  "Stop a running Android emulator."
  (interactive)
  (let* ((emulator (android-avd--read-running-emulator))
         (result (if (android-avd--use-cli-p)
                     (android-avd--run-cli "emulator" "stop" emulator)
                   (android-avd--run-adb "-s" emulator "emu" "kill")))
         (status (car result)))
    (if (zerop status)
        (message "Stopped Android emulator %s" emulator)
      (error "Unable to stop Android emulator %s:\n%s"
             emulator (cdr result)))))

(defun android-avd-wipe-data ()
  "Start an AVD with its user data wiped."
  (interactive)
  (let ((avd (android-avd--read-name "Wipe data and start AVD: ")))
    (when (yes-or-no-p (format "Wipe all data for AVD %s and start it? " avd))
      (android--log "wiping data for AVD %s" avd)
      (unless (android-avd--start-exclusive-command
               (format "*android-emulator-%s*" avd)
               (android-tool-path "emulator")
               "-avd" avd "-wipe-data")
        (android--log "emulator for %s is already running or being started" avd)))))

(defun android-avd--backend-description ()
  "Return a Transient label describing the configured and active AVD backend."
  (format "Backend (%s -> %s)"
          android-avd-backend
          (android-avd--effective-backend)))

;;;###autoload (autoload 'android-avd "android-mode-avd" nil t)
(transient-define-prefix android-avd ()
  "Create and manage Android Virtual Devices."
  ["Options"
   ("-c" "Cold boot (android-cli)" "--cold")
   ("-H" "Headless (android-cli)" "--headless")
   ("b" android-avd-select-backend
    :description android-avd--backend-description
    :transient t)]
  ["AVD"
   ("l" "List AVDs" android-avd-list)
   ("c" "Create AVD" android-avd-create)
   ("i" "Install system image" android-avd-install-system-image)
   ("d" "Delete AVD" android-avd-delete)
   ("w" "Wipe data and start" android-avd-wipe-data)]
  ["Emulator"
   ("s" "Start emulator" android-avd-start)
   ("k" "Stop emulator" android-avd-stop)])

(provide 'android-mode-avd)

;;; android-mode-avd.el ends here
