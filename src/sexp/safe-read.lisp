;;;; Safe read for untrusted text (0.4.0, serdes-protocol#10).
;;;;
;;;; Eclector reads with a private readtable and a client:
;;;; - `#` is default-deny: its sub-table holds only the plain-data
;;;;   sub-chars; our own `#` reader macro reads the numeric argument
;;;;   (at most MAX-DIGITS digits) and refuses any other sub-char with
;;;;   SEXP-UNSAFE-SYNTAX before anything after the sub-char is read.
;;;; - INTERPRET-SYMBOL on the client compares names with the allowlist;
;;;;   it never interns and never looks a package up.
;;;; - `(`, `#(` and `'` count depth and refuse on open.
;;;; - Backquote and comma are refused (:dispatch-macro).
;;;; - Nothing costs more than linear time or memory in the input
;;;;   (serdes-protocol#38): a `#(` / `#*` length prefix must equal the
;;;;   element count; number tokens and #B/#O/#X/#R digits stop at
;;;;   MAX-DIGITS, float exponents at *MAX-FLOAT-EXPONENT*.
;;;; Exported Eclector API only.

(in-package #:sexp-protocol)

(defclass safe-client ()
  ((symbols :initarg :symbols :reader safe-client-symbols)
   (unknown-symbol :initarg :unknown-symbol :reader safe-client-unknown-symbol))
  (:documentation "Eclector client of SAFE-READ-SEXP: no interning, no evaluation."))

(defvar *safe-depth* 0
  "Open lists, vectors and quotes around the reader, during SAFE-READ-SEXP.")

(defvar *safe-max-depth* +default-max-depth+
  "MAX-DEPTH of the running SAFE-READ-SEXP.")

(defvar *safe-max-digits* 10000
  "MAX-DIGITS of the running SAFE-READ-SEXP.")

;;; Refusal

(defun %refuse (reason &key (restartable t))
  "Signal SEXP-UNSAFE-SYNTAX REASON. With RESTARTABLE, a USE-VALUE restart
(associated with the condition) returns its value."
  (let ((message (format nil "refused ~(~a~)" reason)))
    (if restartable
        (restart-case (error 'sexp-unsafe-syntax :reason reason :message message)
          (use-value (value)
            :report "Use a value in place of the refused datum."
            :interactive (lambda ()
                           (format *query-io* "Value (read with CL:READ): ")
                           (force-output *query-io*)
                           (list (read *query-io*)))
            value))
        (error 'sexp-unsafe-syntax :reason reason :message message))))

(defun %suppressed-p ()
  (eclector.reader:state-value eclector.reader:*client* 'cl:*read-suppress*))

(defun %skip (stream count)
  "Read COUNT objects from STREAM with read suppression: tokens are not
interpreted, refused constructs inside are skipped without a signal."
  (when (plusp count)
    (eclector.reader:call-with-state-value
     eclector.reader:*client*
     (lambda ()
       (dotimes (i count)
         (eclector.reader:read stream t nil t)))
     'cl:*read-suppress* t)))

(defun %refuse-construct (stream reason count)
  "Refuse a construct that still owns COUNT objects on STREAM. Signals before
reading them; after USE-VALUE skips them. Under suppression only skips.
Always one value: zero values would make Eclector drop the next datum."
  (if (%suppressed-p)
      (progn (%skip stream count) nil)
      (let ((value (%refuse reason)))
        (%skip stream count)
        value)))

;;; `#` gate

(defparameter *allowed-sharpsign-sub-chars*
  '(#\\ #\* #\| #\B #\X #\O #\R
    ;; Eclector's invalid-sub-char functions: a reader error, so a decode error.
    #\Space #\Tab #\Newline #\Return #\Page #\Backspace #\< #\))
  "Sub-chars of `#` kept from Eclector's standard readtable. `#(` is kept too,
wrapped for depth and length; `#*` is wrapped for length and #B/#O/#X/#R for
digits. Every other sub-char is refused.")

(defun %sub-char-reason (sub-char)
  (case (char-upcase sub-char)
    (#\. :read-eval)
    (#\S :structure)
    ((#\+ #\-) :feature-expression)
    (#\: :uninterned-symbol)
    ((#\= #\#) :label)
    (t :dispatch-macro)))

(defun %sub-char-objects (sub-char)
  "Objects the refused construct still owns after its sub-char."
  (case sub-char
    ((#\+ #\-) 2)
    (#\# 0)
    (t 1)))

(defun %sharpsign-dispatcher (readtable)
  "The `#` reader macro of READTABLE. Reads the numeric argument itself, at
most *SAFE-MAX-DIGITS* digits (Eclector's parse of it is quadratic), then calls
the sub-char's function; an unknown sub-char becomes a refusal."
  (lambda (stream char)
    (declare (ignore char))
    (let ((parameter nil)
          (digits 0))
      (loop for sub-char = (read-char stream t nil t)
            for value = (digit-char-p sub-char)
            while value
            do (when (> (incf digits) *safe-max-digits*)
                 (%refuse :numeric-argument :restartable nil))
               (setf parameter (+ (* 10 (or parameter 0)) value))
            finally (let ((function (eclector.readtable:get-dispatch-macro-character
                                     readtable #\# sub-char)))
                      (return
                       (if function
                           (funcall function stream sub-char parameter)
                           (%refuse-construct stream
                                              (%sub-char-reason sub-char)
                                              (%sub-char-objects sub-char)))))))))

;;; Depth

(defun %depth-counting (function)
  "Wrap reader macro FUNCTION: count one level, refuse :DEPTH before reading."
  (lambda (&rest arguments)
    (let ((*safe-depth* (1+ *safe-depth*)))
      (when (> *safe-depth* *safe-max-depth*)
        (%refuse :depth :restartable nil))
      (apply function arguments))))

;;; Length and digits (serdes-protocol#38)

(defun %length-checked (function)
  "Wrap the `#(` or `#*` FUNCTION: read the elements without the length
prefix, then refuse :VECTOR-LENGTH unless the prefix equals their count.
Eclector would allocate the prefix's length before reading."
  (lambda (stream sub-char parameter)
    (let ((vector (funcall function stream sub-char nil)))
      (if (or (null parameter)
              (%suppressed-p)
              (= parameter (length vector)))
          vector
          (%refuse :vector-length)))))

(defun %digits-bounded (readtable function)
  "Wrap the #B, #O, #X or #R FUNCTION: take its token (up to whitespace, a
terminating macro char or the end), refuse :DIGITS past *SAFE-MAX-DIGITS*
characters, else hand the token and its terminator to FUNCTION. Eclector's
parse is quadratic in the digits."
  (lambda (stream sub-char parameter)
    (let ((token (make-string-output-stream))
          (length 0))
      (loop for char = (read-char stream nil nil t)
            while char
            do (when (member (eclector.readtable:syntax-type readtable char)
                             '(:whitespace :terminating-macro))
                 (unread-char char stream)
                 ;; FUNCTION sees the same terminator as before.
                 (write-char char token)
                 (loop-finish))
               (when (<= (incf length) *safe-max-digits*)
                 (write-char char token)))
      (if (and (> length *safe-max-digits*) (not (%suppressed-p)))
          (%refuse :digits)
          (with-input-from-string (in (get-output-stream-string token))
            (funcall function in sub-char parameter))))))

(defun %too-many-digits-p (token)
  "True when TOKEN holds more than *SAFE-MAX-DIGITS* decimal digits: Eclector
builds numbers digit by digit, in time quadratic in their count."
  (let ((count 0))
    (loop for char across token
            thereis (and (digit-char-p char)
                         (> (incf count) *safe-max-digits*)))))

;;; Backquote and comma

(defun %refuse-backquote (stream char)
  (declare (ignore char))
  (%refuse-construct stream :dispatch-macro 1))

(defun %refuse-comma (stream char)
  (declare (ignore char))
  (when (member (peek-char nil stream nil nil) '(#\@ #\.))
    (read-char stream))
  (%refuse-construct stream :dispatch-macro 1))

;;; Readtable

(defun %make-safe-readtable ()
  (let* ((standard eclector.reader:*readtable*)
         (readtable (eclector.readtable:copy-readtable standard)))
    ;; A fresh, empty `#` sub-table: default-deny.
    (eclector.readtable:make-dispatch-macro-character readtable #\# t)
    (dolist (sub-char *allowed-sharpsign-sub-chars*)
      (eclector.readtable:set-dispatch-macro-character
       readtable #\# sub-char
       (eclector.readtable:get-dispatch-macro-character standard #\# sub-char)))
    (eclector.readtable:set-dispatch-macro-character
     readtable #\# #\(
     (%depth-counting
      (%length-checked
       (eclector.readtable:get-dispatch-macro-character standard #\# #\())))
    (eclector.readtable:set-dispatch-macro-character
     readtable #\# #\*
     (%length-checked
      (eclector.readtable:get-dispatch-macro-character standard #\# #\*)))
    (dolist (sub-char '(#\B #\O #\X #\R))
      (eclector.readtable:set-dispatch-macro-character
       readtable #\# sub-char
       (%digits-bounded
        readtable
        (eclector.readtable:get-dispatch-macro-character standard #\# sub-char))))
    (dolist (char '(#\( #\'))
      (eclector.readtable:set-macro-character
       readtable char
       (%depth-counting (eclector.readtable:get-macro-character standard char))))
    (eclector.readtable:set-macro-character readtable #\` #'%refuse-backquote)
    (eclector.readtable:set-macro-character readtable #\, #'%refuse-comma)
    (eclector.readtable:set-macro-character
     readtable #\# (%sharpsign-dispatcher readtable) t)
    readtable))

(defparameter *safe-readtable* (%make-safe-readtable)
  "Eclector readtable of SAFE-READ-SEXP. Read-only after load.")

;;; Client

(defun %allowed-symbol (client name keywordp)
  (find-if (lambda (symbol)
             (and (eq keywordp (keywordp symbol))
                  (string= name (symbol-name symbol))))
           (safe-client-symbols client)))

(defmethod eclector.reader:interpret-symbol
    ((client safe-client) stream package-indicator name internp)
  (declare (ignore stream internp))
  (flet ((unknown (keywordp)
           (let ((policy (safe-client-unknown-symbol client)))
             (case policy
               (:error (%refuse :unknown-symbol))
               (:string (copy-seq name))
               (t (funcall policy (copy-seq name) keywordp))))))
    (case package-indicator
      (:current (cond ((string= name "NIL") nil)
                      ((string= name "T") t)
                      ((%allowed-symbol client name nil))
                      (t (unknown nil))))
      (:keyword (or (%allowed-symbol client name t) (unknown t)))
      ;; NIL (`#:`) cannot get here: `#:` is refused at the gate.
      ((nil) (%refuse :uninterned-symbol))
      ;; A package name: refused before any package lookup.
      (t (%refuse :qualified-symbol)))))

;;; Backstops: unreachable with *SAFE-READTABLE*; a wrong readtable refuses
;;; instead of evaluating.

;;; Float exponents (serdes-protocol#32): Eclector computes 10^exponent as a
;;; bignum, so `1e1000000000` would keep the reader busy. Tokens are checked
;;; before Eclector interprets them.

(defparameter *max-float-exponent* 1000
  "Largest |exponent| SAFE-READ-SEXP reads in a float token. The widest
float's range ends near 1e308; the rest is headroom for long mantissas.")

(defun %exponent-too-large-p (token)
  "True when TOKEN has float syntax (CLHS 2.3.1) and an exponent past
*MAX-FLOAT-EXPONENT*. Reads at most the exponent's significant digits."
  (let ((end (length token))
        (i 0)
        (digits 0))
    (flet ((sign-at (k) (and (< k end) (find (char token k) "+-"))))
      (when (sign-at i) (incf i))
      (loop while (and (< i end)
                       (or (digit-char-p (char token i)) (char= #\. (char token i))))
            do (when (digit-char-p (char token i)) (incf digits))
               (incf i))
      (when (and (plusp digits)
                 (< i end)
                 (find (char token i) "eEsSfFdDlL"))
        (incf i)
        (when (sign-at i) (incf i))
        (let* ((start (or (position #\0 token :start i :test-not #'char=) end))
               (significant (- end start)))
          (and (< i end)
               (every #'digit-char-p (subseq token i))
               (or (> significant 6)
                   (and (plusp significant)
                        (> (parse-integer token :start start)
                           *max-float-exponent*)))))))))

(defmethod eclector.reader:interpret-token :around
  ((client safe-client) stream token escape-ranges)
  (declare (ignore stream))
  ;; An escaped token is a symbol: Eclector builds no number from it.
  (cond ((or escape-ranges (%suppressed-p)) (call-next-method))
        ((%too-many-digits-p token) (%refuse :digits))
        ((%exponent-too-large-p token) (%refuse :exponent))
        (t (call-next-method))))

(defmethod eclector.reader:evaluate-expression ((client safe-client) expression)
  (declare (ignore expression))
  (%refuse :read-eval :restartable nil))

(defmethod eclector.reader:make-structure-instance ((client safe-client) name initargs)
  (declare (ignore name initargs))
  (%refuse :structure :restartable nil))

(defmethod eclector.reader:check-feature-expression ((client safe-client) feature-expression)
  (declare (ignore feature-expression))
  (%refuse :feature-expression :restartable nil))

(defmethod eclector.reader:evaluate-feature-expression ((client safe-client) feature-expression)
  (declare (ignore feature-expression))
  (%refuse :feature-expression :restartable nil))

;;; Length cap on stream sources (serdes-protocol#40). Eclector reads with
;;; CL:READ-CHAR, so the cap sits in a stream between it and the caller's
;;; stream. Reads, unreads and peeks go through to the caller's stream, so
;;; the character after a token is left there as CL:READ leaves it.

(defclass %length-capped-stream (trivial-gray-streams:fundamental-character-input-stream)
  ((source :initarg :source :reader %capped-source)
   (limit :initarg :limit :reader %capped-limit)
   (count :initform 0 :accessor %capped-count))
  (:documentation "SOURCE as read by one SAFE-READ-SEXP: refuses the
character past LIMIT with SEXP-LIMIT-ERROR (:MAX-LENGTH)."))

(defun %length-refusal (limit)
  (error 'sexp-limit-error
         :reason :input-length :limit :max-length :value limit
         :message (format nil "input longer than max-length ~d characters" limit)))

(defmethod stream-element-type ((stream %length-capped-stream))
  'character)

(defmethod trivial-gray-streams:stream-read-char ((stream %length-capped-stream))
  (let ((char (read-char (%capped-source stream) nil :eof)))
    (when (and (characterp char)
               (> (incf (%capped-count stream)) (%capped-limit stream)))
      (%length-refusal (%capped-limit stream)))
    char))

(defmethod trivial-gray-streams:stream-unread-char ((stream %length-capped-stream) char)
  (decf (%capped-count stream))
  (unread-char char (%capped-source stream))
  nil)

(defmethod trivial-gray-streams:stream-peek-char ((stream %length-capped-stream))
  (peek-char nil (%capped-source stream) nil :eof))

(defmethod trivial-gray-streams:stream-listen ((stream %length-capped-stream))
  (listen (%capped-source stream)))

(defmethod close ((stream %length-capped-stream) &key abort)
  (declare (ignore abort))
  ;; The caller's stream stays open.
  nil)

;;; Entry point

(defun %safe-read-sexp (source eof-error-p symbols unknown-symbol max-depth
                        &key (eof-value :eof) (max-digits 10000)
                          (max-length *sexp-max-length*) preserve-whitespace)
  (check-type symbols list)
  (check-type unknown-symbol (or (member :string :error) function))
  (check-type max-depth (integer 0))
  (check-type max-digits (integer 1))
  (check-type max-length (or null (integer 0)))
  (let ((eclector.reader:*client*
          (make-instance 'safe-client :symbols symbols
                                      :unknown-symbol unknown-symbol))
        (eclector.reader:*readtable* *safe-readtable*)
        (*safe-depth* 0)
        (*safe-max-depth* max-depth)
        (*safe-max-digits* max-digits)
        (*read-suppress* nil)
        (*read-eval* nil)
        (*read-base* 10)
        (*read-default-float-format* 'single-float))
    (flet ((read-one (stream)
             (if preserve-whitespace
                 (eclector.reader:read-preserving-whitespace stream eof-error-p eof-value)
                 (eclector.reader:read stream eof-error-p eof-value))))
      (handler-case
          (etypecase source
            (string
             (with-input-from-string (stream source)
               (read-one stream)))
            ((vector (unsigned-byte 8))
             (with-input-from-string
                 (stream (encoding-protocol:decode-octets source :encoding :utf-8))
               (read-one stream)))
            (stream
             (read-one (if max-length
                           (make-instance '%length-capped-stream
                                          :source source :limit max-length)
                           source))))
        ;; SERDES-ERRORs (refusals) are not caught: the caller's handlers see
        ;; them with USE-VALUE live.
        ((and error (not serdes-error)) (e)
          (error 'serdes-decode-error
                 :message (format nil "sexp safe read failed: ~A" e)
                 :cause e))))))

(defun safe-read-sexp (source &key symbols (unknown-symbol :string)
                                (max-depth +default-max-depth+)
                                (max-digits 10000) (max-length *sexp-max-length*)
                                (eof-error-p t) eof-value preserve-whitespace)
  "Read one datum from SOURCE (a string, a UTF-8 octet vector or a character
input stream) without interning or evaluating. Symbols read as the SYMBOLS
entry of that name; any other token reads as UNKNOWN-SYMBOL says: :STRING
gives its name, :ERROR refuses it, a function of (NAME KEYWORDP) gives its
value (NAME in the reader's case, KEYWORDP true for :NAME). Refused syntax
signals SEXP-UNSAFE-SYNTAX (USE-VALUE replaces the datum, except for :DEPTH,
:NUMERIC-ARGUMENT and :INPUT-LENGTH); other bad input, an error in the
function included, signals SERDES-DECODE-ERROR.

Limits keep time and memory linear in the input: nesting past MAX-DEPTH
(:DEPTH), a number or #B/#O/#X/#R token with more than MAX-DIGITS digits
(:DIGITS), a `#` numeric argument longer than MAX-DIGITS (:NUMERIC-ARGUMENT),
a `#(` or `#*` length prefix other than the element count (:VECTOR-LENGTH),
a float exponent past *MAX-FLOAT-EXPONENT* (:EXPONENT).

MAX-LENGTH (default *SEXP-MAX-LENGTH*, 16 Mi; NIL: no cap) bounds the
characters this read takes from a stream SOURCE, whitespace, comments and
the character after a final token included: the next one signals
SEXP-LIMIT-ERROR (reason :INPUT-LENGTH, limit :MAX-LENGTH, value MAX-LENGTH).
A string or octet source is in memory already and is not counted.

With PRESERVE-WHITESPACE true, leave the delimiter for the next read, as
CL:READ-PRESERVING-WHITESPACE does. A complete list or string then needs
no lookahead on a live stream. A token still needs a delimiter or EOF.

EOF-ERROR-P NIL: input that holds only whitespace and comments returns
EOF-VALUE, as CL:READ; input that ends inside a datum still signals
SERDES-DECODE-ERROR (its cause an END-OF-FILE)."
  (%safe-read-sexp source eof-error-p symbols unknown-symbol max-depth
                   :eof-value eof-value :max-digits max-digits
                   :max-length max-length :preserve-whitespace preserve-whitespace))
