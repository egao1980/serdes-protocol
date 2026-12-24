;;;; Contract: reference events (#47) and partial documents (#48).
;;;; See docs/refs-partial.md. Failing until both are built.
;;;;
;;;; Probe formats stand in for real parsers: the protocol owns the option
;;;; surface, the restart and the conditions; json-protocol and yaml-protocol
;;;; own the closing-off rules.

(in-package #:serdes-protocol/tests)

;;; :probe-partial reads characters up to a terminating ".".
;;;   "ab."  complete: "ab"
;;;   "ab"   end of input inside the document: SERDES-SYNTAX-ERROR, EOF-P true
;;;   "a!b." a bad character: SERDES-SYNTAX-ERROR at 1, EOF-P false
;;;   "a#"   a limit: a plain SERDES-DECODE-ERROR, never closed
;;; Both syntax errors offer CLOSE-DOCUMENT, which returns what was read.
;;; DECODE returns two values, as yaml-protocol's does.

(defclass partial-probe-backend (serdes-backend)
  ((restart-p :initarg :restart-p :initform t :reader probe-restart-p)))

(defun %probe-syntax-error (text position eof-p read restart-p)
  (flet ((signal-it ()
           (error 'serdes-syntax-error
                  :message (if eof-p "end of input before ." "bad character")
                  :position position :line 1 :column position :eof-p eof-p)))
    (if restart-p
        (restart-case (signal-it)
          (close-document ()
            :report "Return what was read."
            (values (coerce (reverse read) 'string) :second)))
        (progn (signal-it) text))))

(defmethod backend-decode ((backend partial-probe-backend) source &key)
  (let ((source (if (stringp source) source (map 'string #'code-char source)))
        (read '()))
    (loop for i from 0
          for c across source
          do (case c
               (#\. (return-from backend-decode
                      (values (coerce (reverse read) 'string) :second)))
               (#\! (return-from backend-decode
                      (%probe-syntax-error source i nil read (probe-restart-p backend))))
               (#\# (error 'serdes-decode-error :message "probe limit"))
               (t (push c read))))
    (%probe-syntax-error source (length source) t read (probe-restart-p backend))))

(register-format :probe-partial (make-instance 'partial-probe-backend))
(register-format :probe-strict (make-instance 'partial-probe-backend :restart-p nil))

;;; Conditions

(deftest refs-partial-condition-classes
  (ok (subtypep 'serdes-parse-error 'serdes-decode-error))
  (ok (subtypep 'serdes-syntax-error 'serdes-parse-error))
  (let ((c (make-condition 'serdes-syntax-error :position 4 :line 2 :column 1 :eof-p t)))
    (ok (eql 4 (serdes-parse-error-position c)))
    (ok (eql 2 (serdes-parse-error-line c)))
    (ok (eql 1 (serdes-parse-error-column c)))
    (ok (eq t (serdes-syntax-error-eof-p c))))
  (let ((c (make-condition 'serdes-syntax-error)))
    (ok (null (serdes-parse-error-position c)) "unknown position: NIL")
    (ok (null (serdes-parse-error-line c)))
    (ok (null (serdes-parse-error-column c)))
    (ok (null (serdes-syntax-error-eof-p c)))))

;;; CLOSE-DOCUMENT, the restart function

(deftest refs-partial-close-document-function
  (ok (null (close-document)) "no restart: NIL, as CL:CONTINUE")
  (ok (null (close-document (make-condition 'serdes-syntax-error))))
  ;; Strict DECODE plus a handler that closes: what :PARTIAL T is made of.
  (ok (equal "ab"
             (handler-bind ((serdes-syntax-error #'close-document))
               (decode "ab" :format :probe-partial))))
  (ok (equal "a"
             (handler-bind ((serdes-syntax-error
                              (lambda (c) (close-document c))))
               (decode "a!b." :format :probe-partial)))))

;;; DECODE :PARTIAL

(deftest refs-partial-decode-strict-unchanged
  (ok (equal '("ab" :second) (multiple-value-list (decode "ab." :format :probe-partial)))
      "without :partial the backend's values pass as before")
  (ok (signals (decode "ab" :format :probe-partial) 'serdes-syntax-error))
  (ok (signals (decode "ab" :format :probe-partial :partial nil) 'serdes-syntax-error)))

(deftest refs-partial-decode-complete
  (ok (equal '("ab" nil) (multiple-value-list (decode "ab." :format :probe-partial :partial t)))
      "complete: (values primary NIL); the backend's second value is dropped"))

(deftest refs-partial-decode-eof
  (destructuring-bind (value incomplete)
      (multiple-value-list (decode "ab" :format :probe-partial :partial t))
    (ok (equal "ab" value))
    (ok (typep incomplete 'serdes-syntax-error))
    (ok (eq t (serdes-syntax-error-eof-p incomplete)))
    (ok (eql 2 (serdes-parse-error-position incomplete)))))

(deftest refs-partial-decode-first-error
  (destructuring-bind (value incomplete)
      (multiple-value-list (decode "a!b." :format :probe-partial :partial t))
    (ok (equal "a" value) "what came before the error; the rest is ignored")
    (ok (null (serdes-syntax-error-eof-p incomplete)))
    (ok (eql 1 (serdes-parse-error-position incomplete)))))

(deftest refs-partial-decode-octets
  (ok (equal '("ab" nil) (multiple-value-list
                          (decode-octets (map '(vector (unsigned-byte 8)) #'char-code "ab.")
                                         :format :probe-partial :partial t))))
  (ok (equal "ab" (decode-octets (map '(vector (unsigned-byte 8)) #'char-code "ab")
                                 :format :probe-partial :partial t))))

(deftest refs-partial-decode-never-closes-limits
  (ok (signals (decode "a#" :format :probe-partial :partial t) 'serdes-decode-error)
      "a limit is not a syntax error: no close"))

(deftest refs-partial-decode-backend-without-restart
  (ok (signals (decode "ab" :format :probe-strict :partial t) 'serdes-syntax-error)
      "a backend that offers no CLOSE-DOCUMENT fails as in strict mode"))

;;; Event parser options: :ALIASES and :PARTIAL

(defclass option-probe-backend (serdes-backend) ())

(defvar *option-probe-keys* :unset
  "The keys the last option probe parser was made with.")

(defmethod backend-make-event-parser ((backend option-probe-backend) source
                                      &rest keys &key max-depth max-string-length
                                                   aliases partial)
  (declare (ignore max-depth max-string-length aliases partial))
  (setf *option-probe-keys* (loop for (k v) on keys by #'cddr
                                  unless (member k '(:max-depth :max-string-length))
                                    collect k and collect v))
  (make-instance 'probe-parser :backend backend :source source
                               :stream (make-string-input-stream source) :owned t))

(register-format :probe-options (make-instance 'option-probe-backend))

(deftest refs-partial-event-keys-reach-the-backend
  (with-event-parser (p "a" :format :probe-options :aliases :reference :partial t)
    (declare (ignorable p))
    (ok (equal '(:aliases :reference :partial t) *option-probe-keys*)))
  (map-events (lambda (event value) (declare (ignore event value)))
              "a" :format :probe-options :aliases :reference)
  (ok (equal '(:aliases :reference) *option-probe-keys*))
  (close-event-parser (make-event-parser "a" :format :probe-options :partial t))
  (ok (equal '(:partial t) *option-probe-keys*)))

(deftest refs-partial-event-defaults-pass-nothing
  ;; Defaults are not passed, so backends that never heard of the keys work.
  (with-event-parser (p "a" :format :probe-options)
    (declare (ignorable p))
    (ok (null *option-probe-keys*)))
  (with-event-parser (p "a" :format :probe-options :aliases :replay :partial nil)
    (declare (ignorable p))
    (ok (null *option-probe-keys*)))
  ;; The #16 probe backend takes neither key and still works with the defaults.
  (ok (equal '((:value "a"))
             (let ((out '()))
               (map-events (lambda (e v) (push (list e v) out)) "a"
                           :format :probe-events :aliases :replay :partial nil)
               out))))

(deftest refs-partial-event-aliases-checked
  (ok (signals (make-event-parser "a" :format :probe-options :aliases :copy) 'type-error)
      ":aliases is :replay or :reference"))

;;; :ANCHOR and :REFERENCE are ordinary events: the façade passes them on.

(defclass reference-probe-backend (serdes-backend) ())
(defclass reference-probe-parser (probe-parser) ())

(defmethod backend-make-event-parser ((backend reference-probe-backend) source
                                      &key max-depth max-string-length (aliases :replay))
  (declare (ignore max-depth max-string-length))
  (assert (eq aliases :reference))
  (make-instance 'reference-probe-parser :backend backend :source source
                                         :stream (make-string-input-stream source) :owned t))

(defmethod parse-next-event ((parser reference-probe-parser))
  ;; One event per line: "&x" anchors, "*x" refers, anything else is a value.
  (let ((line (read-line (probe-stream parser) nil nil)))
    (cond ((null line) (values nil nil))
          ((char= #\& (char line 0)) (values :anchor (subseq line 1)))
          ((char= #\* (char line 0)) (values :reference (subseq line 1)))
          (t (values :value line)))))

(register-format :probe-references (make-instance 'reference-probe-backend))

(deftest refs-partial-reference-events-pass-through
  (let ((out '()))
    (map-events (lambda (e v) (push (list e v) out))
                (format nil "&x~%a~%*x") :format :probe-references :aliases :reference)
    (ok (equal '((:anchor "x") (:value "a") (:reference "x")) (nreverse out)))))

(deftest refs-partial-event-parser-incomplete-default
  (ok (null (event-parser-incomplete (make-instance 'serdes-event-parser))))
  (with-event-parser (p "a" :format :probe-events)
    (loop while (parse-next-event p))
    (ok (null (event-parser-incomplete p)))))
