;;;; serdes-protocol conditions.
;;;;
;;;; SERDES-ERROR is the root. ENCODE and DECODE signal SERDES-ENCODE-ERROR and
;;;; SERDES-DECODE-ERROR for a backend ERROR that is not a SERDES-ERROR
;;;; (src/protocol.lisp, Errors). CAUSE (0.3.0) is that backend condition, the
;;;; same object (EQ); it is NIL for the errors serdes signals itself
;;;; (SERDES-UNKNOWN-FORMAT, the stream and event-parser defaults) and for the
;;;; SERDES-ERRORs a backend makes. MESSAGE is the report text.
;;;;
;;;; Parse errors (0.6.0, #48):
;;;;   serdes-decode-error
;;;;     serdes-parse-error     position line column (NIL when unknown)
;;;;       serdes-syntax-error  eof-p
;;;; POSITION is a 0-based character offset, LINE 1-based, COLUMN 0-based.
;;;; EOF-P: the input ended inside a document (truncation); false for a
;;;; character the grammar rejects. Format syntax errors (json, yaml) inherit
;;;; SERDES-SYNTAX-ERROR. A parser that has a document to close offers the
;;;; CLOSE-DOCUMENT restart, associated with the condition.

(in-package #:serdes-protocol)

(define-condition serdes-error (error)
  ((message :initarg :message :reader serdes-error-message :initform nil)
   (cause :initarg :cause :reader serdes-error-cause :initform nil))
  (:report (lambda (c s)
             (format s "Serdes error~@[: ~a~]" (serdes-error-message c)))))

(define-condition serdes-encode-error (serdes-error) ())
(define-condition serdes-decode-error (serdes-error) ())

(define-condition serdes-parse-error (serdes-decode-error)
  ((position :initarg :position :initform nil :reader serdes-parse-error-position)
   (line :initarg :line :initform nil :reader serdes-parse-error-line)
   (column :initarg :column :initform nil :reader serdes-parse-error-column))
  (:report (lambda (c s)
             (format s "Serdes error~@[: ~a~]" (serdes-error-message c))
             (cond ((serdes-parse-error-line c)
                    (format s " at line ~a~@[, column ~a~]"
                            (serdes-parse-error-line c)
                            (serdes-parse-error-column c)))
                   ((serdes-parse-error-position c)
                    (format s " at position ~a" (serdes-parse-error-position c))))))
  (:documentation "The text could not be decoded at a known place.
POSITION: 0-based character offset into the decoded text. LINE: 1-based.
COLUMN: 0-based. Each is NIL when unknown."))

(define-condition serdes-syntax-error (serdes-parse-error)
  ((eof-p :initarg :eof-p :initform nil :reader serdes-syntax-error-eof-p))
  (:documentation "The text is not well formed at POSITION.
EOF-P is true when the input ended inside a document (truncation), false
for a character the grammar rejects. A parser with a document to close
offers the CLOSE-DOCUMENT restart, associated with this condition."))

(define-condition serdes-unknown-format (serdes-error)
  ((format :initarg :format :reader serdes-unknown-format-format))
  (:report (lambda (c s)
             (format s "Unknown serdes format ~S~@[: ~a~]"
                     (serdes-unknown-format-format c)
                     (serdes-error-message c)))))
