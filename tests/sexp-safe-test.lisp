;;;; sexp-protocol safe read (0.4.0, serdes-protocol#10). Contract: cl-stack
;;;; docs/capabilities/serdes.md, "SEXP safe read".

(in-package #:serdes-protocol/tests)

(defvar *safe-probe-called* nil
  "Set by SAFE-PROBE's slot initform: true once a constructor ran.")

(defstruct safe-probe
  (x (setf *safe-probe-called* t)))

(defun fresh-probe-name ()
  "A symbol name that no package the tests look in has."
  (loop for name = (format nil "SAFE-PROBE-~36R" (random (expt 36 10)))
        unless (or (find-symbol name :keyword)
                   (find-symbol name :cl-user)
                   (find-symbol name :serdes-protocol/tests)
                   (find-symbol name :sexp-protocol))
          return name))

(defun interned-anywhere-p (name)
  (or (find-symbol name :keyword)
      (find-symbol name :cl-user)
      (find-symbol name :serdes-protocol/tests)
      (find-symbol name :sexp-protocol)
      (some (lambda (p) (nth-value 1 (find-symbol name p)))
            (list-all-packages))))

(defun unsafe-reason (thunk)
  "The reason of the SEXP-UNSAFE-SYNTAX that THUNK signals, or :NONE."
  (handler-case (progn (funcall thunk) :none)
    (sexp-protocol:sexp-unsafe-syntax (c)
      (sexp-protocol:sexp-unsafe-syntax-reason c))))

(defun read-replacing (text value &rest options)
  "SAFE-READ-SEXP of TEXT, answering each SEXP-UNSAFE-SYNTAX with USE-VALUE VALUE."
  (handler-bind ((sexp-protocol:sexp-unsafe-syntax
                   (lambda (c) (use-value value c))))
    (apply #'sexp-protocol:safe-read-sexp text options)))

(defun octets-of (string)
  (map '(simple-array (unsigned-byte 8) (*)) #'char-code string))

(deftest safe-read-plain-data
  (ok (equalp '(1 2.5 1/2 "s" #\a #\Space #(1 2) nil t)
              (sexp-protocol:safe-read-sexp
               "(1 2.5 1/2 \"s\" #\\a #\\Space #(1 2) nil t)")))
  (ok (eql 31 (sexp-protocol:safe-read-sexp "#x1F")))
  (ok (eql 5 (sexp-protocol:safe-read-sexp "#b101")))
  (ok (eql 7 (sexp-protocol:safe-read-sexp "#| note |# 7 ; tail")))
  (ok (equal '("k" . 1) (sexp-protocol:safe-read-sexp "(\"k\" . 1)")))
  (ok (null (sexp-protocol:safe-read-sexp "()")))
  (ok (equal '(quote 1) (sexp-protocol:safe-read-sexp "'1")))
  (ok (equalp #*101 (sexp-protocol:safe-read-sexp "#*101")))
  (ok (equal '(1 2) (sexp-protocol:safe-read-sexp (octets-of "(1 2)"))))
  (ok (equal '((1) (2))
             (with-input-from-string (s "(1) (2)")
               (list (sexp-protocol:safe-read-sexp s)
                     (sexp-protocol:safe-read-sexp s))))))

(deftest safe-read-symbols
  (ok (equal (list 'permit :confined "OTHER" "PERMIT" "Mixed" t nil)
             (sexp-protocol:safe-read-sexp
              "(permit :confined other :permit |Mixed| t nil)"
              :symbols '(permit :confined))))
  (ok (equal '("FOO" "BAR") (sexp-protocol:safe-read-sexp "(foo :bar)")))
  (ok (eq :unknown-symbol
          (unsafe-reason (lambda ()
                           (sexp-protocol:safe-read-sexp
                            "foo" :unknown-symbol :error)))))
  (ok (eq 'permit (sexp-protocol:safe-read-sexp
                   "permit" :symbols '(permit) :unknown-symbol :error)))
  (ok (equal '(1 :x) (read-replacing "(1 foo)" :x :unknown-symbol :error))))

(deftest safe-read-unknown-symbol-function
  ;; serdes-protocol#20: a function gets (name keywordp); its value is the datum.
  (let ((calls '()))
    (ok (equal '(permit "plan-mode" "MyPolicy" (:kw "OPT") t nil)
               (sexp-protocol:safe-read-sexp
                "(permit plan-mode \"MyPolicy\" :opt t nil)"
                :symbols '(permit)
                :unknown-symbol (lambda (name keywordp)
                                  (push (list name keywordp) calls)
                                  (if keywordp
                                      (list :kw name)
                                      (string-downcase name))))))
    (ok (equal '(("OPT" t) ("PLAN-MODE" nil)) calls)))
  (ok (equal '("Mixed") (sexp-protocol:safe-read-sexp
                         "(|Mixed|)" :unknown-symbol (lambda (n k) (declare (ignore k)) n))))
  ;; Not called for allowlisted words or refused syntax.
  (ok (eq :qualified-symbol
          (unsafe-reason (lambda ()
                           (sexp-protocol:safe-read-sexp
                            "cl-user::foo" :unknown-symbol (lambda (n k) (declare (ignore k)) n))))))
  ;; An error in the function is a decode error.
  (ok (signals (sexp-protocol:safe-read-sexp
                "foo" :unknown-symbol (lambda (n k) (declare (ignore n k)) (error "no")))
               'serdes-decode-error))
  (ok (signals (sexp-protocol:safe-read-sexp "foo" :unknown-symbol :bogus)
               'type-error))
  ;; Backend keys.
  (let ((down (lambda (n k) (declare (ignore k)) (string-downcase n))))
    (ok (equal '("abc")
               (backend-decode (sexp-protocol:make-sexp-backend :safe t :unknown-symbol down)
                               "(abc)")))
    (ok (equal '("abc")
               (backend-decode (sexp-protocol:make-sexp-backend)
                               "(abc)" :safe t :unknown-symbol down)))))

(deftest safe-read-never-interns
  (let ((name (fresh-probe-name)))
    (ok (equal (list name name)
               (sexp-protocol:safe-read-sexp (format nil "(~a :~a)" name name))))
    (ok (not (interned-anywhere-p name))))
  (let ((name (fresh-probe-name)))
    (ok (eq :qualified-symbol
            (unsafe-reason (lambda ()
                             (sexp-protocol:safe-read-sexp
                              (format nil "cl-user::~a" name))))))
    (ok (eq :qualified-symbol
            (unsafe-reason (lambda ()
                             (sexp-protocol:safe-read-sexp
                              (format nil "cl-user:~a" name))))))
    (ok (eq :qualified-symbol
            (unsafe-reason (lambda ()
                             (sexp-protocol:safe-read-sexp
                              (format nil "no-such-package-zz::~a" name))))))
    (ok (not (interned-anywhere-p name)))))

(deftest safe-read-refuses-dispatch
  (setf *safe-probe-called* nil)
  (dolist (case '(("#.(setf serdes-protocol/tests::*safe-probe-called* t)" :read-eval)
                  ("#S(serdes-protocol/tests::safe-probe)" :structure)
                  ("#+sbcl 1" :feature-expression)
                  ("#-sbcl 1" :feature-expression)
                  ("#:foo" :uninterned-symbol)
                  ("(#1=(1) #1#)" :label)
                  ("#'car" :dispatch-macro)
                  ("#P\"/etc/passwd\"" :dispatch-macro)
                  ("#C(1 2)" :dispatch-macro)
                  ("#2A((1))" :dispatch-macro)))
    (destructuring-bind (text reason) case
      (ok (eq reason
              (unsafe-reason (lambda () (sexp-protocol:safe-read-sexp text))))
          text)))
  (ok (null *safe-probe-called*)))

(deftest safe-read-use-value
  (setf *safe-probe-called* nil)
  (ok (equal '(1 :replaced 3) (read-replacing "(1 #.(boom) 3)" :replaced)))
  (ok (equal '(0 2) (read-replacing "(#S(serdes-protocol/tests::safe-probe :x 1) 2)" 0)))
  (ok (equal '("A" "X" "C") (read-replacing "(a cl-user::x c)" "X")))
  (ok (equal '(:f 2) (read-replacing "(#+sbcl 1 2)" :f)))
  (ok (null *safe-probe-called*)))

(deftest safe-read-depth
  (ok (equal '(((1))) (sexp-protocol:safe-read-sexp "(((1)))" :max-depth 3)))
  (ok (eq :depth (unsafe-reason (lambda ()
                                  (sexp-protocol:safe-read-sexp
                                   "((((1))))" :max-depth 3)))))
  (ok (eq :depth (unsafe-reason (lambda ()
                                  (sexp-protocol:safe-read-sexp
                                   "#(#(#(#(1))))" :max-depth 3)))))
  (ok (eq :depth (unsafe-reason (lambda ()
                                  (sexp-protocol:safe-read-sexp
                                   (make-string 100000 :initial-element #\()))))))

(deftest safe-read-errors
  (ok (subtypep 'sexp-protocol:sexp-unsafe-syntax 'serdes-decode-error))
  (dolist (text '("" "   " "(1 2" ")" "#\\NoSuchCharName" "\"open"))
    (ok (signals (sexp-protocol:safe-read-sexp text) 'serdes-decode-error) text)))

(deftest safe-backend-decode
  (let ((*serdes-backend* (sexp-protocol:make-sexp-backend :safe t))
        (*serdes-format* :sexp))
    (let ((decoded (decode (encode (sample-hash) :format :sexp) :format :sexp)))
      (ok (hash-table-p decoded))
      (ok (string= "hello" (gethash "msg" decoded)))
      (ok (eq :null (gethash "null" decoded)))
      (ok (equalp #(1 2 3) (gethash "items" decoded))))
    (let ((name (fresh-probe-name)))
      (ok (eq :qualified-symbol
              (unsafe-reason (lambda ()
                               (decode (format nil "(:object (\"k\" . cl-user::~a))" name)
                                       :format :sexp)))))
      (ok (not (interned-anywhere-p name))))
    (ok (eq :read-eval
            (unsafe-reason (lambda () (decode "#.(boom)" :format :sexp))))))
  (let ((*serdes-backend* (sexp-protocol:make-sexp-backend :safe t :symbols '(:ok)))
        (*serdes-format* :sexp))
    (ok (eq :ok (gethash "s" (decode "(:object (\"s\" . :ok))" :format :sexp))))
    (ok (equal "OTHER" (gethash "s" (decode "(:object (\"s\" . :other))" :format :sexp))))))

(deftest safe-backend-decode-keys
  (let ((name (fresh-probe-name)))
    (ok (eq :qualified-symbol
            (unsafe-reason (lambda ()
                             (backend-decode (sexp-protocol:make-sexp-backend)
                                             (format nil "(cl-user::~a)" name)
                                             :safe t)))))
    (ok (not (interned-anywhere-p name)))))

(deftest safe-use-sexp-backend
  (unwind-protect
       (progn
         (sexp-protocol:use-sexp-backend :safe t)
         (ok (eq :structure
                 (unsafe-reason (lambda ()
                                  (decode "#S(serdes-protocol/tests::safe-probe)"
                                          :format :sexp))))))
    (sexp-protocol:use-sexp-backend)))

(defun %within (seconds thunk)
  "Call THUNK in a new thread: its value, or :TIMEOUT after SECONDS."
  (let ((thread (concurrency-protocol:make-thread thunk :name "serdes-test-within")))
    (handler-case (concurrency-protocol:join-thread thread :timeout seconds)
      (concurrency-protocol:join-timeout ()
        (concurrency-protocol:destroy-thread thread)
        :timeout))))

;;; #32: a float exponent is bounded before Eclector computes the power of ten.
(deftest safe-read-float-exponent
  (dolist (text '("1e1000000000" "1e-1000000000" "1d400000000" "-1.5E+99999999"))
    (ok (eq :exponent
            (%within 1 (lambda ()
                         (unsafe-reason (lambda () (sexp-protocol:safe-read-sexp text))))))
        text)
    (ok (eq :exponent
            (%within 1 (lambda ()
                         (unsafe-reason
                          (lambda ()
                            (backend-decode (sexp-protocol:make-sexp-backend :safe t)
                                            text))))))
        text))
  (ok (eql 1.5 (sexp-protocol:safe-read-sexp "1.5")))
  (ok (eql 100.0 (sexp-protocol:safe-read-sexp "1e2")))
  (ok (eql 1.0d-300 (sexp-protocol:safe-read-sexp "1d-300")))
  (ok (eql 1.0 (sexp-protocol:safe-read-sexp "1e00000000000000000000")))
  (ok (equal "1E1000000000X" (sexp-protocol:safe-read-sexp "1e1000000000x")))
  (ok (equal '(0 2) (read-replacing "(1e1000000000 2)" 0))))

;;; #38 and the reader audit: no allocation or time out of proportion to the input.
(defun bounded-reason (text &rest options)
  "The refusal reason of SAFE-READ-SEXP on TEXT within 1 s: :NONE, or :TIMEOUT."
  (%within 1 (lambda ()
               (unsafe-reason (lambda () (apply #'sexp-protocol:safe-read-sexp text options))))))

(deftest safe-read-vector-length
  (dolist (text '("#3000000(0)" "#3000000*0" "#1000000000(0)" "#1000000000*1"
                  "(:id \"a\" :args (#3000000(0)))" "#2(1 2 3)" "#3(1 2)" "#2*101"))
    (ok (eq :vector-length (bounded-reason text)) text))
  (ok (equalp #(1 2) (sexp-protocol:safe-read-sexp "#(1 2)")))
  (ok (equalp #(1 2) (sexp-protocol:safe-read-sexp "#2(1 2)")))
  (ok (equalp #*101 (sexp-protocol:safe-read-sexp "#*101")))
  (ok (equalp #*101 (sexp-protocol:safe-read-sexp "#3*101")))
  (ok (equalp #() (sexp-protocol:safe-read-sexp "#0()")))
  (ok (equal '(0 2) (read-replacing "(#3000000(0) 2)" 0)))
  (ok (equal '(0 2) (read-replacing "(#3000000*1 2)" 0))))

(deftest safe-read-digits
  (let* ((long (make-string 200000 :initial-element #\7))
         (bits (make-string 200000 :initial-element #\1)))
    (dolist (text (list long (format nil "-~a" long) (format nil "1.~a" long)
                        (format nil "~a/3" long) (format nil "1/~a" long)
                        (format nil "~aabc" long) (format nil "#x~a" long)
                        (format nil "#b~a" bits) (format nil "#36r~a" long)))
      (ok (eq :digits (bounded-reason text)) (subseq text 0 12)))
    (dolist (text (list (format nil "#~ar0" long) (format nil "#~a(1)" long)
                        (format nil "#~a=1" long) (format nil "#~aA()" long)))
      (ok (eq :numeric-argument (bounded-reason text)) (subseq text 0 12)))
    (ok (equal '(0 2) (read-replacing (format nil "(~a 2)" long) 0)))
    (ok (equal '(0 2) (read-replacing (format nil "(#x~a 2)" long) 0)))
    (ok (equal (list "A" 0 1) (read-replacing (format nil "(a #x~a 1)" long) 0)))
    (ok (equal '(0 3) (read-replacing (format nil "(#36r~a 3)" long) 0))))
  (let ((digits (make-string 10000 :initial-element #\9)))
    (ok (eql (parse-integer digits) (sexp-protocol:safe-read-sexp digits)))
    (ok (eql (parse-integer digits :radix 16)
             (sexp-protocol:safe-read-sexp (format nil "#x~a" digits)))))
  (ok (eql 1234 (sexp-protocol:safe-read-sexp "1234" :max-digits 4)))
  (ok (eq :digits (bounded-reason "12345" :max-digits 4)))
  (ok (eq :digits (bounded-reason "1.2345" :max-digits 4)))
  (ok (eq :digits (bounded-reason "#x12345" :max-digits 4)))
  (ok (eql 31 (sexp-protocol:safe-read-sexp "#x1F" :max-digits 2)))
  (ok (equal "12345" (sexp-protocol:safe-read-sexp "|12345|" :max-digits 4)))
  (ok (eq :digits
          (unsafe-reason (lambda ()
                           (backend-decode (sexp-protocol:make-sexp-backend :safe t
                                                                            :max-digits 3)
                                           "1234"))))))

;;; #37: EOF-ERROR-P NIL tells a clean end of input from a cut-off datum.
(deftest safe-read-eof
  (dolist (text (list "" "   " "; c" "#| c |#"
                      (format nil " ; a~% #| b |# ~%")))
    (ok (eq :done (sexp-protocol:safe-read-sexp text :eof-error-p nil :eof-value :done))
        text)
    (ok (eq :done (sexp-protocol:safe-read-sexp (octets-of text)
                                                :eof-error-p nil :eof-value :done))
        text)
    (ok (signals (sexp-protocol:safe-read-sexp text) 'serdes-decode-error) text))
  (ok (null (sexp-protocol:safe-read-sexp "" :eof-error-p nil)))
  (dolist (text '("(1 2" "\"open" "#(1" "'" "#" "#12" "#|open"))
    (ok (handler-case
            (progn (sexp-protocol:safe-read-sexp text :eof-error-p nil :eof-value :done)
              nil)
          (serdes-decode-error (c) (typep (serdes-error-cause c) 'end-of-file)))
        text))
  (ok (equal '((1) (2))
             (with-input-from-string (s "(1) (2) ; end")
               (loop for v = (sexp-protocol:safe-read-sexp s :eof-error-p nil :eof-value s)
                     until (eq v s)
                     collect v)))))

;;; #40: a stream source has a cap on the characters one read takes.
(defclass endless-stream (trivial-gray-streams:fundamental-character-input-stream)
  ((head :initarg :head :accessor endless-head)
   (fill :initarg :fill :reader endless-fill))
  (:documentation "HEAD's characters, then FILL forever: a peer that never ends a datum."))

(defmethod trivial-gray-streams:stream-read-char ((s endless-stream))
  (if (plusp (length (endless-head s)))
      (prog1 (char (endless-head s) 0)
        (setf (endless-head s) (subseq (endless-head s) 1)))
      (endless-fill s)))

(defmethod trivial-gray-streams:stream-unread-char ((s endless-stream) char)
  (setf (endless-head s) (format nil "~c~a" char (endless-head s)))
  nil)

(defun endless (head fill)
  (make-instance 'endless-stream :head head :fill fill))

(deftest safe-read-preserve-whitespace
  (testing "A complete list or string needs no character from the next message"
    ;; The cap makes even a single read into the padding fail.
    (dolist (text '("()" "(1)" "\"done\""))
      (ok (equal (sexp-protocol:safe-read-sexp text)
                 (sexp-protocol:safe-read-sexp (endless text #\Space)
                                               :max-length (length text)
                                               :preserve-whitespace t)))))
  (with-input-from-string (in "(1) 2 #| end |#")
    (ok (equal '(1) (sexp-protocol:safe-read-sexp in :preserve-whitespace t)))
    (ok (eql #\Space (read-char in)))
    (ok (= 2 (sexp-protocol:safe-read-sexp in :preserve-whitespace t)))
    (ok (eql #\Space (read-char in)))
    (ok (eq :done (sexp-protocol:safe-read-sexp in :preserve-whitespace t
                                                   :eof-error-p nil :eof-value :done))))
  (with-input-from-string (in "(1) 2")
    (ok (equal '(1) (sexp-protocol:safe-read-sexp in)))
    (ok (eql #\2 (read-char in))))
  (ok (signals (sexp-protocol:safe-read-sexp "(1" :preserve-whitespace t
                                                  :eof-error-p nil)
               'serdes-decode-error)))

(defun limit-of (thunk)
  "(LIMIT VALUE REASON) of the SEXP-LIMIT-ERROR THUNK signals within 2 s,
:NONE, or :TIMEOUT."
  (%within 2 (lambda ()
               (handler-case (progn (funcall thunk) :none)
                 (sexp-protocol:sexp-limit-error (c)
                   (list (sexp-protocol:sexp-limit-error-limit c)
                         (sexp-protocol:sexp-limit-error-value c)
                         (sexp-protocol:sexp-unsafe-syntax-reason c)))))))

(deftest safe-read-max-length
  (ok (subtypep 'sexp-protocol:sexp-limit-error 'sexp-protocol:sexp-unsafe-syntax))
  (ok (eql (* 16 1024 1024) sexp-protocol:*sexp-max-length*))
  (let ((cap '(:max-length 1000 :input-length)))
    ;; Endless string, token and list from a peer.
    (dolist (case (list (cons "\"" #\a) (cons "" #\a) (cons "(" #\1)
                        (cons "(" #\Space) (cons ";" #\a)))
      (ok (equal cap (limit-of (lambda ()
                                 (sexp-protocol:safe-read-sexp
                                  (endless (car case) (cdr case))
                                  :max-length 1000))))
          (car case)))
    (flet ((capped (thunk)
             ;; %WITHIN runs THUNK in a new thread: bind the special there.
             (lambda ()
               (let ((sexp-protocol:*sexp-max-length* 1000))
                 (funcall thunk)))))
      (ok (equal cap (limit-of (capped (lambda ()
                                         (sexp-protocol:safe-read-sexp (endless "(" #\a)))))))
      (ok (equal cap (limit-of (capped (lambda ()
                                         (backend-decode (sexp-protocol:make-sexp-backend)
                                                         (endless "\"" #\a))))))))
    (ok (equal cap (limit-of (lambda ()
                               (backend-decode (sexp-protocol:make-sexp-backend
                                                :max-length 1000)
                                               (endless "(" #\a))))))
    (ok (equal cap (limit-of (lambda ()
                               (backend-decode (sexp-protocol:make-sexp-backend)
                                               (endless "(" #\a)
                                               :max-length 1000)))))
    (ok (equal cap (limit-of (lambda ()
                               (let ((in (make-input-stream (endless "(" #\a)
                                                            :format :sexp)))
                                 (let ((sexp-protocol:*sexp-max-length* 1000))
                                   (stream-decode-value in))))))))
  ;; Within the cap; the cap counts one read, not the whole stream.
  (with-input-from-string (s "(1 2 3) (4 5 6) abc")
    (ok (equal '(1 2 3) (sexp-protocol:safe-read-sexp s :max-length 8)))
    (ok (equal '(4 5 6) (sexp-protocol:safe-read-sexp s :max-length 8)))
    (ok (equal "ABC" (sexp-protocol:safe-read-sexp s :max-length 8)))
    (ok (null (read-char s nil nil))))
  ;; The character after a token is left on the caller's stream.
  (with-input-from-string (s "abc)")
    (ok (equal "ABC" (sexp-protocol:safe-read-sexp s :max-length 4)))
    (ok (eql #\) (read-char s nil nil))))
  (ok (equal '(:max-length 3 :input-length)
             (limit-of (lambda ()
                         (with-input-from-string (s "abcd")
                           (sexp-protocol:safe-read-sexp s :max-length 3))))))
  ;; NIL: no cap.
  (ok (= 20000 (length (sexp-protocol:safe-read-sexp
                        (make-string-input-stream
                         (format nil "\"~a\"" (make-string 20000 :initial-element #\a)))
                        :max-length nil))))
  ;; Not restartable: no USE-VALUE.
  (ok (eq t (%within 2 (lambda ()
                         (block refused
                           (handler-bind ((sexp-protocol:sexp-limit-error
                                            (lambda (c)
                                              (return-from refused
                                                (null (find-restart 'use-value c))))))
                             (sexp-protocol:safe-read-sexp (endless "(" #\a)
                                                           :max-length 10))))))))
