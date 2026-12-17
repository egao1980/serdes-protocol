(in-package #:serdes-protocol/tests)

(defun %ht (&rest pairs)
  (let ((h (make-hash-table :test #'equal)))
    (loop for (k v) on pairs by #'cddr
          do (setf (gethash k h) v))
    h))

(deftest sexp-stream-values
  (let ((raw (with-output-to-string (o)
               (let ((out (make-output-stream o :format :sexp)))
                 (stream-encode-value out (%ht "a" 1))
                 (stream-encode-value out #(2 3))))))
    (with-input-from-string (i raw)
      (let ((in (make-input-stream i :format :sexp)))
        (let ((v1 (stream-decode-value in))
              (v2 (stream-decode-value in)))
          (ok (hash-table-p v1))
          (ok (= 1 (gethash "a" v1)))
          (ok (equalp #(2 3) v2))
          (ok (eq :eof (stream-decode-value in))))))))

(deftest sexp-stream-multiline
  (let* ((text (format nil "line1~%line2"))
         (wire (with-output-to-string (raw)
                 (let ((out (make-output-stream raw :format :sexp)))
                   (stream-encode-value out text)
                   (stream-encode-value out 42)))))
    (dolist (safe '(nil t))
      (let* ((backend (sexp-protocol:make-sexp-backend :safe safe))
             (in (backend-make-input-stream backend (make-string-input-stream wire))))
        (ok (equal text (stream-decode-value in)))
        (ok (eql 42 (stream-decode-value in)))
        (ok (eq :eof (stream-decode-value in)))))))

(deftest sexp-stream-boundaries
  (dolist (safe '(nil t))
    (let ((backend (sexp-protocol:make-sexp-backend :safe safe)))
      (flet ((input (text)
               (backend-make-input-stream backend (make-string-input-stream text))))
        (let ((in (input (format nil "(1~% 2) 3 ; end"))))
          (ok (equal '(1 2) (stream-decode-value in)))
          (ok (eql 3 (stream-decode-value in)))
          (ok (eq :eof (stream-decode-value in))))
        (ok (signals (stream-decode-value (input "\"unfinished")) 'serdes-decode-error))
        (ok (signals (backend-decode backend "") 'serdes-decode-error))))))

(deftest sexp-stream-safe-options
  (let* ((*serdes-format* :sexp)
         (*serdes-backend* (sexp-protocol:make-sexp-backend
                            :safe t :symbols '(:ok) :unknown-symbol :error))
         (raw (make-string-input-stream (format nil "#(:ok~% :null) :other")))
         (in (make-input-stream raw :format :sexp)))
    (ok (equalp #(:ok :null) (stream-decode-value in)))
    (ok (signals (stream-decode-value in) 'sexp-protocol:sexp-unsafe-syntax))))

(deftest map-jsonl-sexp
  ;; map-jsonl is format-agnostic line decode; use :sexp lines
  (let ((raw (with-output-to-string (o)
               (let ((out (make-output-stream o :format :sexp)))
                 (stream-encode-value out 1)
                 (stream-encode-value out 2))))
        (acc '()))
    (map-jsonl (lambda (v) (push v acc)) raw :format :sexp)
    (ok (equal '(2 1) acc))))

(deftest jsonl-keeps-line-boundaries
  ;; The test backend returns its source unchanged. Each call must see
  ;; exactly one line, including any spaces between tokens.
  (let ((*serdes-format* :json)
        (*serdes-backend* (make-instance 'octet-backend))
        (lines '()))
    (map-jsonl (lambda (line) (push line lines)) (format nil "[1, 2]~%3"))
    (ok (equal '("3" "[1, 2]") lines))))

(deftest jsonl-skips-blank-lines
  ;; #35 (12): blank lines are skipped, as in jsonlines and jq.
  (let ((*serdes-format* :json)
        (*serdes-backend* (make-instance 'octet-backend))
        (lines '()))
    (map-jsonl (lambda (line) (push line lines))
               (format nil "1~%~%  ~%2~%~C~%" #\Tab))
    (ok (equal '("2" "1") lines))))

(deftest jsonl-max-line-length
  ;; #35 (12): :MAX-LINE-LENGTH bounds a line before it is buffered whole.
  (let ((*serdes-format* :json)
        (*serdes-backend* (make-instance 'octet-backend))
        (text (format nil "12345~%~a~%" (make-string 100 :initial-element #\7))))
    (let ((lines '()))
      (map-jsonl (lambda (line) (push line lines)) text :max-line-length 100)
      (ok (= 2 (length lines))))
    (let ((lines '()))
      (ok (signals (map-jsonl (lambda (line) (push line lines)) text :max-line-length 99)
                   'serdes-decode-error))
      (ok (equal '("12345") lines)))
    (let ((lines '()))
      (ok (signals (do-jsonl (line text :max-line-length 99)
                     (push line lines))
                   'serdes-decode-error))
      (ok (equal '("12345") lines)))))

(deftest close-character-streams
  (loop for raw in (list (make-string-input-stream "123") (make-string-output-stream))
        for wrap in (list #'make-input-stream #'make-output-stream)
        for stream = (funcall wrap raw :format :sexp)
        do (ok (open-stream-p stream))
           (ok (close stream))
           (ok (not (open-stream-p stream)))
           (ok (not (open-stream-p raw)))
           (close stream)
           (ok (not (open-stream-p stream)))))

(defclass binary-close-probe (trivial-gray-streams:fundamental-binary-input-stream
                              trivial-gray-streams:fundamental-binary-output-stream)
  ((calls :initform nil :accessor close-calls)))

(defmethod stream-element-type ((stream binary-close-probe))
  '(unsigned-byte 8))

(defmethod close :before ((stream binary-close-probe) &key abort)
  (push abort (close-calls stream)))

(deftest close-binary-streams
  (dolist (wrap (list #'make-input-stream #'make-output-stream))
    (dolist (abort '(nil t))
      (let* ((raw (make-instance 'binary-close-probe))
             (stream (funcall wrap raw :format :sexp :element-type '(unsigned-byte 8))))
        (ok (open-stream-p stream))
        (ok (close stream :abort abort))
        (ok (not (open-stream-p stream)))
        (ok (not (open-stream-p raw)))
        (close stream :abort (not abort))
        (ok (equal (list abort) (close-calls raw)))))))
