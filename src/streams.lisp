(in-package #:serdes-protocol)

;;;; Gray stream wrappers + value-at-a-time / JSONL / event-parser GFs.

(defclass serdes-input-stream ()
  ((underlying :initarg :underlying :reader underlying-stream)
   (backend :initarg :backend :reader stream-backend)))

(defclass serdes-output-stream ()
  ((underlying :initarg :underlying :reader underlying-stream)
   (backend :initarg :backend :reader stream-backend)))

(defclass serdes-character-input-stream
    (serdes-input-stream trivial-gray-streams:fundamental-character-input-stream)
  ())

(defclass serdes-character-output-stream
    (serdes-output-stream trivial-gray-streams:fundamental-character-output-stream)
  ())

(defclass serdes-binary-input-stream
    (serdes-input-stream trivial-gray-streams:fundamental-binary-input-stream)
  ())

(defclass serdes-binary-output-stream
    (serdes-output-stream trivial-gray-streams:fundamental-binary-output-stream)
  ())

(defmethod stream-element-type ((s serdes-character-input-stream)) 'character)
(defmethod stream-element-type ((s serdes-character-output-stream)) 'character)
(defmethod stream-element-type ((s serdes-binary-input-stream)) '(unsigned-byte 8))
(defmethod stream-element-type ((s serdes-binary-output-stream)) '(unsigned-byte 8))

(defmethod trivial-gray-streams:stream-read-char ((s serdes-character-input-stream))
  (read-char (underlying-stream s) nil :eof))

(defmethod trivial-gray-streams:stream-unread-char ((s serdes-character-input-stream) char)
  (unread-char char (underlying-stream s)))

(defmethod trivial-gray-streams:stream-listen ((s serdes-character-input-stream))
  (listen (underlying-stream s)))

(defmethod trivial-gray-streams:stream-write-char ((s serdes-character-output-stream) char)
  (write-char char (underlying-stream s)))

(defmethod trivial-gray-streams:stream-line-column ((s serdes-character-output-stream))
  (ignore-errors (trivial-gray-streams:stream-line-column (underlying-stream s))))

(defmethod trivial-gray-streams:stream-finish-output ((s serdes-character-output-stream))
  (finish-output (underlying-stream s)))

(defmethod trivial-gray-streams:stream-force-output ((s serdes-character-output-stream))
  (force-output (underlying-stream s)))

(defmethod trivial-gray-streams:stream-read-byte ((s serdes-binary-input-stream))
  (read-byte (underlying-stream s) nil :eof))

(defmethod trivial-gray-streams:stream-write-byte ((s serdes-binary-output-stream) byte)
  (write-byte byte (underlying-stream s)))

(defmethod trivial-gray-streams:stream-finish-output ((s serdes-binary-output-stream))
  (finish-output (underlying-stream s)))

(defmethod trivial-gray-streams:stream-force-output ((s serdes-binary-output-stream))
  (force-output (underlying-stream s)))

(defmethod close ((s serdes-input-stream) &key abort)
  (when (open-stream-p s)
    (close (underlying-stream s) :abort abort)
    (call-next-method)))

(defmethod close ((s serdes-output-stream) &key abort)
  (when (open-stream-p s)
    (close (underlying-stream s) :abort abort)
    (call-next-method)))

;;; Factories

(defgeneric backend-make-input-stream (backend underlying &key element-type)
  (:documentation "Wrap UNDERLYING input stream for BACKEND."))

(defgeneric backend-make-output-stream (backend underlying &key element-type)
  (:documentation "Wrap UNDERLYING output stream for BACKEND."))

(defmethod backend-make-input-stream ((backend serdes-backend) underlying
                                      &key (element-type 'character))
  (cond
    ((subtypep element-type 'character)
     (make-instance 'serdes-character-input-stream
                    :underlying underlying :backend backend))
    ((equal element-type '(unsigned-byte 8))
     (make-instance 'serdes-binary-input-stream
                    :underlying underlying :backend backend))
    (t (error 'serdes-error
              :message (format nil "unsupported element-type ~S" element-type)))))

(defmethod backend-make-output-stream ((backend serdes-backend) underlying
                                       &key (element-type 'character))
  (cond
    ((subtypep element-type 'character)
     (make-instance 'serdes-character-output-stream
                    :underlying underlying :backend backend))
    ((equal element-type '(unsigned-byte 8))
     (make-instance 'serdes-binary-output-stream
                    :underlying underlying :backend backend))
    (t (error 'serdes-error
              :message (format nil "unsupported element-type ~S" element-type)))))

(defun %default-element-type (format)
  (if (format-binary-p format)
      '(unsigned-byte 8)
      'character))

(defun make-input-stream (underlying &key (format *serdes-format*)
                                       (element-type nil element-type-p))
  (backend-make-input-stream
   (%backend-for format) underlying
   :element-type (if element-type-p element-type (%default-element-type format))))

(defun make-output-stream (underlying &key (format *serdes-format*)
                                        (element-type nil element-type-p))
  (backend-make-output-stream
   (%backend-for format) underlying
   :element-type (if element-type-p element-type (%default-element-type format))))

;;; Value-at-a-time (JSONL / one-sexp-per-line)

(defgeneric stream-encode-value (stream value &key)
  (:documentation "Write one VALUE (e.g. one JSON line + newline)."))

(defgeneric stream-decode-value (stream &key)
  (:documentation "Read one complete value, or :eof."))

(defmethod stream-encode-value ((stream serdes-character-output-stream) value &key)
  (backend-encode (stream-backend stream) value :stream (underlying-stream stream))
  (write-char #\Newline (underlying-stream stream))
  value)

(defun %read-bounded-line (stream max-length)
  "The next line of STREAM without its newline, or :EOF. With MAX-LENGTH, a
line longer than that signals SERDES-DECODE-ERROR before it is buffered whole."
  (if (null max-length)
      (read-line stream nil :eof)
      (let ((line (make-string-output-stream))
            (count 0))
        (loop for char = (read-char stream nil nil)
              do (cond ((null char)
                        (return (if (zerop count) :eof (get-output-stream-string line))))
                       ((char= char #\Newline)
                        (return (get-output-stream-string line)))
                       ((>= count max-length)
                        (error 'serdes-decode-error
                               :message (format nil "line longer than ~D characters"
                                                max-length)))
                       (t (write-char char line)
                          (incf count)))))))

(defmethod stream-decode-value ((stream serdes-character-input-stream)
                                &key max-line-length)
  "One value per line. Lines that are blank after trimming whitespace are
skipped. MAX-LINE-LENGTH (characters, or NIL) bounds a line."
  (check-type max-line-length (or null (integer 0)))
  (loop for line = (%read-bounded-line (underlying-stream stream) max-line-length)
        do (cond ((eq line :eof) (return :eof))
                 ((string= "" (string-trim '(#\Space #\Tab #\Return #\Page) line)))
                 (t (return (backend-decode (stream-backend stream) line))))))

;;; JSONL helpers

(defun %open-jsonl-source (source)
  "→ (values stream close-fn). SOURCE = stream | string | pathname | octets."
  (etypecase source
    (stream (values source (constantly nil)))
    (string
     (let ((s (make-string-input-stream source)))
       (values s (lambda () (close s)))))
    ((vector (unsigned-byte 8))
     (let ((s (make-string-input-stream
               (encoding-protocol:decode-octets source :encoding :utf-8))))
       (values s (lambda () (close s)))))
    (pathname
     (let ((s (open source :direction :input :external-format :utf-8)))
       (values s (lambda () (close s)))))))

(defun map-jsonl (function source &key (format :json) max-line-length)
  "Call FUNCTION with each decoded top-level value from a JSONL SOURCE.
Blank lines are skipped. MAX-LINE-LENGTH (characters) bounds each line; a
longer one signals SERDES-DECODE-ERROR."
  (multiple-value-bind (raw close) (%open-jsonl-source source)
    (unwind-protect
         (let ((in (make-input-stream raw :format format)))
           (loop for v = (stream-decode-value in :max-line-length max-line-length)
                 until (eq v :eof)
                 do (funcall function v)))
      (funcall close)))
  (values))

(defmacro do-jsonl ((var source &key (format :json) max-line-length) &body body)
  `(map-jsonl (lambda (,var) ,@body) ,source :format ,format
                                             :max-line-length ,max-line-length))

;;; Event / pull parse

(defclass serdes-event-parser ()
  ((backend :initarg :backend :reader event-parser-backend)
   (source :initarg :source :reader event-parser-source)))

(defgeneric backend-make-event-parser (backend source &key max-depth max-string-length)
  (:documentation "SOURCE = stream | pathname | octets | string.
MAKE-EVENT-PARSER also passes :ALIASES :REFERENCE and :PARTIAL T, only when
asked. A method that supports them adds ALIASES / PARTIAL to its &KEY."))

(defgeneric parse-next-event (parser)
  (:documentation "→ (values event value). EVENT nil at EOF.
With :ALIASES :REFERENCE a backend may also return :ANCHOR (value: the
anchor name, right before the node it names) and :REFERENCE (value: the
anchor name, in place of a whole node)."))

(defgeneric parse-next-element (parser &key)
  (:documentation "Optional: consume next complete sub-value as one Lisp object."))

(defgeneric close-event-parser (parser)
  (:documentation "Release what PARSER opened itself (e.g. the file for a
pathname SOURCE). A caller-supplied stream stays open. Idempotent; returns NIL.
Backends that own resources add a method and CALL-NEXT-METHOD."))

(defgeneric event-parser-incomplete (parser)
  (:documentation "After EOF of a :PARTIAL T parser: the SERDES-SYNTAX-ERROR
that was closed, or NIL. NIL while reading and for a complete document.
Backends that support :PARTIAL specialise it; the default returns NIL."))

(defmethod backend-make-event-parser ((backend serdes-backend) source
                                      &key max-depth max-string-length)
  (declare (ignore source max-depth max-string-length))
  (error 'serdes-error
         :message (format nil "event parser not implemented for ~A"
                          (class-name (class-of backend)))))

(defmethod parse-next-event ((parser serdes-event-parser))
  (error 'serdes-error :message "parse-next-event not implemented"))

(defmethod parse-next-element ((parser serdes-event-parser) &key)
  (error 'serdes-error :message "parse-next-element not implemented"))

(defmethod close-event-parser ((parser serdes-event-parser))
  nil)

(defmethod event-parser-incomplete ((parser serdes-event-parser))
  nil)

(defun make-event-parser (source &key (format *serdes-format*)
                                   max-depth max-string-length
                                   (aliases :replay) partial)
  "An event parser over SOURCE for FORMAT's backend.
MAX-DEPTH and MAX-STRING-LENGTH always go to BACKEND-MAKE-EVENT-PARSER.
ALIASES is :REPLAY (default, the 0.5.0 events) or :REFERENCE (the backend
emits :ANCHOR and :REFERENCE events); anything else is a TYPE-ERROR.
PARTIAL true: the backend closes the open collections at the first syntax
error or the end of input, then EVENT-PARSER-INCOMPLETE gives the condition.
The backend gets :ALIASES :REFERENCE and :PARTIAL T only when asked, so a
backend that does not accept them fails with an unknown-keyword
PROGRAM-ERROR then, and works unchanged with the defaults."
  (check-type aliases (member :replay :reference))
  (apply #'backend-make-event-parser (%backend-for format) source
         :max-depth max-depth
         :max-string-length max-string-length
         (append (when (eq aliases :reference) '(:aliases :reference))
                 (when partial '(:partial t)))))

;; LET*: the parser initform reads the format binding (#16).
(defmacro with-event-parser ((var source &key (format '*serdes-format*)
                                           max-depth max-string-length
                                           (aliases :replay) partial)
                             &body body)
  "Bind VAR to an event parser over SOURCE for BODY, then CLOSE-EVENT-PARSER it.
MAX-DEPTH, MAX-STRING-LENGTH, ALIASES and PARTIAL go to MAKE-EVENT-PARSER."
  (let ((fmt (gensym "FMT"))
        (declarations (loop while (and (consp (first body))
                                       (eq 'declare (first (first body))))
                            collect (pop body))))
    `(let* ((,fmt ,format)
            (,var (make-event-parser ,source :format ,fmt
                                             :max-depth ,max-depth
                                             :max-string-length ,max-string-length
                                             :aliases ,aliases
                                             :partial ,partial)))
       ,@declarations
       (unwind-protect (progn ,@body)
         (close-event-parser ,var)))))

(defun map-events (function source &key (format *serdes-format*)
                                     max-depth max-string-length
                                     (aliases :replay) partial)
  "Call FUNCTION with (event value) for each pull-parse event until EOF.
MAX-DEPTH, MAX-STRING-LENGTH, ALIASES and PARTIAL go to MAKE-EVENT-PARSER.
The parser is closed on return and on a non-local exit (#17)."
  (with-event-parser (parser source :format format
                                    :max-depth max-depth
                                    :max-string-length max-string-length
                                    :aliases aliases
                                    :partial partial)
    (loop
      (multiple-value-bind (event value) (parse-next-event parser)
        (unless event (return))
        (funcall function event value))))
  (values))
