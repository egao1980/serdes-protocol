(in-package #:sexp-protocol)

(defconstant +default-max-depth+ #+abcl 64 #-abcl 1000
  "Eclector recurses for each list, vector and quote. Leave room on ABCL's
JVM stack to signal a refusal before the interpreter runs out of stack.")

(defclass sexp-backend (serdes-backend)
  ((safe :initarg :safe :initform t :reader %backend-safe)
   (symbols :initarg :symbols :initform nil :reader %backend-symbols)
   (unknown-symbol :initarg :unknown-symbol :initform :string
                   :reader %backend-unknown-symbol)
   (max-depth :initarg :max-depth :initform +default-max-depth+ :reader %backend-max-depth)
   (max-digits :initarg :max-digits :initform 10000 :reader %backend-max-digits)
   (max-length :initarg :max-length :initform :default :reader %backend-max-length
               :documentation "Characters one read may take from a stream; NIL: no
cap; :DEFAULT: *SEXP-MAX-LENGTH* at read time (0.8.0, #40)."))
  (:documentation "The :sexp backend. SAFE (the default) decodes through
SAFE-READ-SEXP with SYMBOLS, UNKNOWN-SYMBOL, MAX-DEPTH, MAX-DIGITS and
MAX-LENGTH; SAFE NIL uses CL:READ (*READ-EVAL* NIL), for trusted text only."))

;;; Safe read (0.4.0, serdes-protocol#10): the condition. The reader is in
;;; safe-read.lisp; API: cl-stack docs/capabilities/serdes.md, "SEXP safe read".

(define-condition sexp-unsafe-syntax (serdes-decode-error)
  ((reason :initarg :reason :reader sexp-unsafe-syntax-reason :initform nil))
  (:report (lambda (c s)
             (format s "Unsafe S-expression syntax ~S~@[: ~a~]"
                     (sexp-unsafe-syntax-reason c)
                     (serdes-error-message c)))))

(define-condition sexp-limit-error (sexp-unsafe-syntax)
  ((limit :initarg :limit :reader sexp-limit-error-limit :initform nil
          :documentation "Which limit: :MAX-LENGTH.")
   (value :initarg :value :reader sexp-limit-error-value :initform nil
          :documentation "The limit in force."))
  (:documentation "Input over a limit of SAFE-READ-SEXP (0.8.0, #40). A
SEXP-UNSAFE-SYNTAX, so a SERDES-DECODE-ERROR; no USE-VALUE restart."))

(defvar *sexp-max-length* (* 16 1024 1024)
  "Default cap on the characters one SAFE-READ-SEXP takes from a stream
source (0.8.0, #40): 16 Mi. NIL: no cap. String and octet sources are in
memory already and are not counted.")

(defun make-sexp-backend (&key (safe t) symbols unknown-symbol max-depth max-digits
                            (max-length :default))
  "A :sexp backend. SAFE (default T): decode with SAFE-READ-SEXP (allowlist
SYMBOLS plus :OBJECT :NULL :TRUE :FALSE); SAFE NIL: CL:READ, for trusted text
only. NIL for the other keys takes the defaults, except MAX-LENGTH: NIL is no
cap, and left out it is *SEXP-MAX-LENGTH* when the backend reads."
  (make-instance 'sexp-backend
                 :safe safe
                 :symbols symbols
                 :unknown-symbol (or unknown-symbol :string)
                 :max-depth (or max-depth +default-max-depth+)
                 :max-digits (or max-digits 10000)
                 :max-length max-length))

(defun %key-string (key)
  (etypecase key
    (string key)
    (symbol (string-downcase (symbol-name key)))))

(defun %alist-p (value)
  (and (consp value)
       (null (cdr (last value)))
       (every (lambda (entry)
                (and (consp entry)
                     (or (stringp (car entry)) (symbolp (car entry)))))
              value)))

(defun %map-list (function list)
  "MAPCAR that keeps a dotted tail: (a b . c) → (f(a) f(b) . f(c))."
  (let* ((head (list nil))
         (tail head))
    (loop for rest = list then (cdr rest)
          while (consp rest)
          do (setf tail (setf (cdr tail) (list (funcall function (car rest)))))
          finally (when rest
                    (setf (cdr tail) (funcall function rest))))
    (cdr head)))

(defun %to-sexpr (value)
  (cond
    ((hash-table-p value)
     (cons :object
           (loop for key being the hash-keys of value using (hash-value child)
                 collect (cons (%key-string key) (%to-sexpr child)))))
    ((%alist-p value)
     (cons :object
           (mapcar (lambda (entry)
                     (cons (%key-string (car entry)) (%to-sexpr (cdr entry))))
                   value)))
    ((stringp value) value)
    ((vectorp value)
     (map 'vector #'%to-sexpr value))
    ((consp value)
     (%map-list #'%to-sexpr value))
    (t value)))

(defun %entries-to-hash (entries)
  (let ((table (make-hash-table :test #'equal)))
    (dolist (entry entries table)
      (setf (gethash (%key-string (car entry)) table)
            (%from-sexpr (cdr entry))))))

(defun %from-sexpr (value)
  "Only the explicit (:OBJECT . entries) form decodes to a hash table; any
other list stays a list (serdes-protocol#33)."
  (cond
    ((and (consp value) (eq (car value) :object))
     (%entries-to-hash (cdr value)))
    ((stringp value) value)
    ((vectorp value)
     (map 'vector #'%from-sexpr value))
    ((consp value)
     (%map-list #'%from-sexpr value))
    (t value)))

(defun %read-sexpr (source eof-error-p)
  (let ((*read-eval* nil)
        (*package* (find-package :cl-user))
        (eof (list :eof)))
    (labels ((read-one (stream)
               (let ((object (read stream nil eof)))
                 (cond ((not (eq object eof)) object)
                       (eof-error-p
                        (error 'serdes-decode-error :message "empty S-expression input"))
                       (t :eof)))))
      (etypecase source
        (string
         (with-input-from-string (stream source)
           (read-one stream)))
        ((vector (unsigned-byte 8))
         (with-input-from-string (stream (encoding-protocol:decode-octets source :encoding :utf-8))
           (read-one stream)))
        (stream
         (read-one source))))))

(defmethod backend-encode ((backend sexp-backend) value &key stream)
  (declare (ignore backend))
  (handler-case
      (let ((payload (%to-sexpr value)))
        (if stream
            (progn
              (prin1 payload stream)
              (values))
            (with-output-to-string (out)
              (prin1 payload out))))
    (serdes-error (e) (error e))
    (error (e)
      (error 'serdes-encode-error
             :message (format nil "sexp encode failed: ~A" e)))))

(defun %decode-sexpr (backend source eof-error-p
                      &key (safe (%backend-safe backend))
                        (symbols (%backend-symbols backend)) unknown-symbol max-depth
                        max-digits (max-length (%backend-max-length backend)))
  (handler-case
      (%from-sexpr
       (if safe
           (%safe-read-sexp source eof-error-p
                            (append symbols '(:object :null :true :false))
                            (or unknown-symbol (%backend-unknown-symbol backend))
                            (or max-depth (%backend-max-depth backend))
                            :max-digits (or max-digits (%backend-max-digits backend))
                            :max-length (if (eq max-length :default)
                                            *sexp-max-length*
                                            max-length))
           (%read-sexpr source eof-error-p)))
    ;; SERDES-ERRORs are not caught, so a USE-VALUE of SEXP-UNSAFE-SYNTAX
    ;; stays reachable through DECODE.
    ((and error (not serdes-error)) (e)
      (error 'serdes-decode-error
             :message (format nil "sexp decode failed: ~A" e)
             :cause e))))

(defmethod backend-decode ((backend sexp-backend) source
                           &rest options
                           &key safe symbols unknown-symbol max-depth max-digits
                             max-length)
  "Keys given here override the backend's."
  (declare (ignore safe symbols unknown-symbol max-depth max-digits max-length))
  (apply #'%decode-sexpr backend source t options))

(defclass sexp-character-input-stream (serdes-character-input-stream) ())

(defmethod backend-make-input-stream ((backend sexp-backend) underlying
                                      &key (element-type 'character))
  (if (subtypep element-type 'character)
      (make-instance 'sexp-character-input-stream :underlying underlying :backend backend)
      (call-next-method)))

(defmethod stream-decode-value ((stream sexp-character-input-stream) &key)
  ;; The reader knows where a datum ends, even across newlines. Only EOF
  ;; between datums is normal. EOF inside a datum remains a decode error.
  (%decode-sexpr (stream-backend stream) (underlying-stream stream) nil))

(defun use-sexp-backend (&rest options
                         &key safe symbols unknown-symbol max-depth max-digits
                           max-length)
  "Register the S-expression backend made from OPTIONS and select it as
*SERDES-FORMAT* / *SERDES-BACKEND*. Returns the backend."
  (declare (ignore safe symbols unknown-symbol max-depth max-digits max-length))
  (let ((backend (apply #'make-sexp-backend options)))
    (register-format :sexp backend)
    (setf *serdes-format* :sexp
          *serdes-backend* backend)))

;; Register only: loading selects no default format (serdes-protocol#34).
(register-format :sexp (make-sexp-backend))
