;;; android-mode-avd-tests.el --- Tests for android-mode AVD -*- lexical-binding: t; -*-

;;; Commentary:

;; Unit tests for AVD helpers and command argument construction.

;;; Code:

(require 'ert)
(require 'android-mode-avd)

(ert-deftest android-mode-avd-parse-command-output ()
  "AVD parsers extract image inventory, CLI lines, and device profile ids."
  (should
   (equal
    (android-avd--parse-system-image-inventory
     "Installed packages:\n\
system-images;android-35;google_apis;x86_64 | 2 | Google APIs Intel x86_64 Atom System Image\n\
system-images;android-35;google_apis;x86_64 | 2 | duplicate\n\
Available Packages:\n\
system-images/android-36/google_apis/x86_64  1.0.0  not installed\r\n")
    '(:installed ("system-images;android-35;google_apis;x86_64")
      :available ("system-images;android-36;google_apis;x86_64"))))
  (should
   (equal
    (android-avd--parse-lines
     "foldable_1_1\r\n\rmedium_phone\r\nmedium_phone\r\n  \r\n")
    '("foldable_1_1" "medium_phone")))
  (should
   (equal
    (android-avd--parse-device-profiles
     "id: 52 or \"pixel_9\"\n\
    Name: Pixel 9\n\
id: \"pixel_9_pro\"\n")
    '("pixel_9" "pixel_9_pro"))))

(ert-deftest android-mode-avd-backend-selection-and-resolution ()
  "Backend selection resolves `auto' and honors explicit switches."
  (let ((android-avd-backend 'auto)
        (android-avd-cli-program "android"))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (name)
                 (and (equal name "android") "/opt/homebrew/bin/android")))
              ((symbol-function 'android-tool-path)
               (lambda (_name) (error "No SDK tool"))))
      (should (equal (android-avd--cli-program) "/opt/homebrew/bin/android"))
      (should (eq (android-avd--effective-backend) 'android-cli))
      (android-avd-select-backend 'avdmanager)
      (should (eq android-avd-backend 'avdmanager))
      (should (eq (android-avd--effective-backend) 'avdmanager))
      (android-avd-select-backend 'android-cli)
      (should (eq (android-avd--effective-backend) 'android-cli))))
  (let ((android-avd-backend 'auto))
    (cl-letf (((symbol-function 'android-avd--cli-program) (lambda () nil)))
      (should (eq (android-avd--effective-backend) 'avdmanager)))))

(ert-deftest android-mode-avd-create-device-builds-command ()
  "AVD creation builds an avdmanager command from its inputs."
  (let (input tool args)
    (cl-letf (((symbol-function 'android-avd--run-tool-with-input)
               (lambda (received-input received-tool &rest received-args)
                 (setq input received-input
                       tool received-tool
                       args received-args)
                 (cons 0 "Created AVD")))
              ((symbol-function 'android--log) #'ignore)
              ((symbol-function 'message) #'ignore))
      (android-avd--create-device
       "Pixel 9" "system-images;android-35;google_apis;x86_64" "pixel_9")
      (should (equal input "no\n"))
      (should (equal tool "avdmanager"))
      (should
       (equal args
              '("create" "avd" "--name" "Pixel 9"
                "--package" "system-images;android-35;google_apis;x86_64"
                "--force" "--device" "pixel_9"))))))

(ert-deftest android-mode-avd-create-downloads-missing-image ()
  "Creating an AVD under `avdmanager' installs a missing system image first."
  (let ((android-avd-backend 'avdmanager)
        installed-package created)
    (cl-letf (((symbol-function 'read-string)
               (lambda (_prompt) "Pixel 9"))
              ((symbol-function 'android-avd--read-system-image)
               (lambda ()
                 (cons "system-images;android-36;google_apis;x86_64" nil)))
              ((symbol-function 'android-avd--device-profiles)
               (lambda () '("pixel_9")))
              ((symbol-function 'completing-read)
               (lambda (_prompt _collection &rest _args) "pixel_9"))
              ((symbol-function 'android-avd--confirm-system-image-install)
               (lambda (package callback)
                 (setq installed-package package)
                 (funcall callback)))
              ((symbol-function 'android-avd--create-device)
               (lambda (name package device)
                 (setq created (list name package device)))))
      (android-avd-create)
      (should
       (equal installed-package
              "system-images;android-36;google_apis;x86_64"))
      (should
       (equal created
              '("Pixel 9"
                "system-images;android-36;google_apis;x86_64"
                "pixel_9"))))))

(ert-deftest android-mode-avd-create-uses-android-cli-profiles ()
  "Creating an AVD under `android-cli' prompts for a profile and runs CLI."
  (let ((android-avd-backend 'android-cli)
        chosen-profile)
    (cl-letf (((symbol-function 'android-avd--cli-device-profiles)
               (lambda () '("medium_phone" "large_desktop")))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _args)
                 (should (equal collection '("medium_phone" "large_desktop")))
                 "large_desktop"))
              ((symbol-function 'android-avd--start-cli-create)
               (lambda (profile &optional _callback)
                 (setq chosen-profile profile))))
      (android-avd-create)
      (should (equal chosen-profile "large_desktop")))))

(ert-deftest android-mode-avd-prefers-android-cli-for-install ()
  "System image installation uses Android CLI when available and honors backend."
  (let ((android-avd-backend 'auto))
    (cl-letf (((symbol-function 'executable-find) (lambda (_name) nil))
              ((symbol-function 'android-avd--cli-sdk-args) (lambda () nil))
              ((symbol-function 'android-tool-path)
               (lambda (name)
                 (pcase name
                   ("android" "/sdk/android")
                   (_ (error "Unexpected tool"))))))
      (should
       (equal
        (android-avd--sdk-install-command
         "system-images;android-36;google_apis;arm64-v8a")
        '("/sdk/android" "sdk" "install"
          "system-images/android-36/google_apis/arm64-v8a")))))
  (let ((android-avd-backend 'avdmanager))
    (cl-letf (((symbol-function 'android-tool-path)
               (lambda (name)
                 (pcase name
                   ("sdkmanager" "/sdk/sdkmanager")
                   (_ (error "Unexpected tool"))))))
      (should
       (equal
        (android-avd--sdk-install-command
         "system-images;android-36;google_apis;arm64-v8a")
        '("/sdk/sdkmanager"
          "system-images;android-36;google_apis;arm64-v8a"))))))

(ert-deftest android-mode-avd-cli-commands-include-sdk-override ()
  "Android CLI commands include `--sdk' when SDK differs from ANDROID_HOME."
  (let ((android-avd-backend 'android-cli)
        (process-environment (cons "ANDROID_HOME=/env/sdk" process-environment)))
    (cl-letf (((symbol-function 'android-avd--cli-program)
               (lambda () "/opt/homebrew/bin/android"))
              ((symbol-function 'android-local-sdk-dir)
               (lambda () "/project/sdk")))
      (should
       (equal
        (android-avd--cli-create-command "medium_phone")
        '("/opt/homebrew/bin/android" "--sdk=/project/sdk"
          "emulator" "create" "medium_phone")))
      (should
       (equal
        (android-avd--start-command "Medium_Phone" '("--cold" "--headless"))
        '("/opt/homebrew/bin/android" "--sdk=/project/sdk"
          "emulator" "start" "--cold" "--headless" "Medium_Phone"))))))

(ert-deftest android-mode-avd-cli-list-delete-stop ()
  "List, delete, and stop commands dispatch to `android emulator' under CLI."
  (let ((android-avd-backend 'android-cli)
        calls displayed)
    (cl-letf (((symbol-function 'android-avd--run-cli)
               (lambda (&rest args)
                 (push args calls)
                 (pcase args
                   ('("emulator" "list") (cons 0 "Medium_Phone\r\n"))
                   ('("emulator" "list" "--long")
                    (cons 0 "AVD ID\tStatus\r\nMedium_Phone\tOffline\r\n"))
                   (_ (cons 0 "")))))
              ((symbol-function 'android-avd--display-output)
               (lambda (title output)
                 (setq displayed (cons title output))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _args) (car collection)))
              ((symbol-function 'yes-or-no-p) (lambda (_prompt) t))
              ((symbol-function 'android-avd--read-running-emulator)
               (lambda () "emulator-5554"))
              ((symbol-function 'message) #'ignore))
      (should (equal (android-list-avd) '("Medium_Phone")))
      (android-avd-list)
      (should (equal displayed
                     '("*android-avds*" . "AVD ID\tStatus\nMedium_Phone\tOffline\n")))
      (android-avd-delete t)
      (android-avd-stop)
      (should (member '("emulator" "remove" "--force" "Medium_Phone") calls))
      (should (member '("emulator" "stop" "emulator-5554") calls)))))

(ert-deftest android-mode-avd-stop-selects-only-emulators ()
  "Stopping an AVD ignores physical devices in adb output."
  (cl-letf (((symbol-function 'android-avd--run-tool)
             (lambda (tool &rest args)
               (if (equal (cons tool args) '("adb" "devices"))
                   (cons 0
                         "List of devices attached\n\
emulator-5554\tdevice\n\
RF8M123456\tdevice\n\
emulator-5556\toffline\n")
                 (error "Unexpected command")))))
    (should (equal (android-avd--running-emulators) '("emulator-5554")))))

(provide 'android-mode-avd-tests)

;;; android-mode-avd-tests.el ends here
