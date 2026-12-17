(in-package #:serdes-protocol/tests)

(defun sample-hash ()
  (let ((table (make-hash-table :test #'equal)))
    (setf (gethash "msg" table) "hello"
          (gethash "null" table) :null
          (gethash "items" table) #(1 2 3))
    table))

(defmacro with-sexp-default (() &body body)
  "BODY with :SEXP as the default format and its registered backend."
  `(let ((*serdes-format* :sexp)
         (*serdes-backend* nil))
     ,@body))

(deftest sexp-hash-roundtrip
  (with-sexp-default ()
    (let* ((encoded (encode (sample-hash) :format :sexp))
           (decoded (decode encoded :format :sexp)))
      (ok (search "hello" encoded))
      (ok (hash-table-p decoded))
      (ok (string= "hello" (gethash "msg" decoded)))
      (ok (eq :null (gethash "null" decoded)))
      (ok (equalp #(1 2 3) (gethash "items" decoded))))))

(deftest sexp-alist-to-hash
  (with-sexp-default ()
    (let ((decoded (decode (encode '((:msg . "hello") ("ok" . t) (:null . :null))
                                   :format :sexp)
                           :format :sexp)))
      (ok (hash-table-p decoded))
      (ok (string= "hello" (gethash "msg" decoded)))
      (ok (eq t (gethash "ok" decoded)))
      (ok (eq :null (gethash "null" decoded))))))

(deftest sexp-octets
  (with-sexp-default ()
    (let* ((octets (encode-to-octets '((:msg . "octets")) :format :sexp))
           (decoded (decode-octets octets :format :sexp)))
      (ok (typep octets '(vector (unsigned-byte 8))))
      (ok (string= "octets" (gethash "msg" decoded))))))

(deftest sexp-lists-stay-lists
  ;; #33: a list is a list, whatever its length and elements (as in JSON).
  (let ((keywords (sexp-protocol:make-sexp-backend :symbols '(:x :y :msg))))
    (dolist (backend (list (find-backend :sexp)
                           (sexp-protocol:make-sexp-backend :safe nil)
                           keywords))
      (dolist (value (list '("x" "y") '("a" "b" "c" "d") '("a" 1 "b" 2)
                           '(:x :y) '(:msg "hello" :x 1)))
        (let ((encoded (backend-encode backend value)))
          (ok (not (search "OBJECT" encoded)) encoded)
          (ok (listp (backend-decode backend encoded)) encoded))))
    (ok (equal '("x" "y") (backend-decode keywords (backend-encode keywords '("x" "y")))))
    (ok (equal '(:x :y) (backend-decode keywords (backend-encode keywords '(:x :y)))))
    (ok (equal '(:msg "hello" :x 1)
               (backend-decode keywords (backend-encode keywords '(:msg "hello" :x 1)))))
    (ok (equal '("a" "b" "c" "d") (backend-decode keywords "(\"a\" \"b\" \"c\" \"d\")")))
    (ok (equal '(("k" . 1)) (backend-decode keywords "((\"k\" . 1))")))
    (ok (= 1 (gethash "k" (backend-decode keywords "(:object (\"k\" . 1))"))))))

(deftest sexp-default-backend-is-safe
  ;; #34: the registered :sexp backend reads safely.
  (with-sexp-default ()
    (let ((name (fresh-probe-name)))
      (ok (equal (list name) (decode (format nil "(~a)" name) :format :sexp)))
      (ok (not (interned-anywhere-p name))))
    (ok (eq :label (unsafe-reason (lambda () (decode "#1=(a . #1#)" :format :sexp)))))
    (ok (eq :dispatch-macro (unsafe-reason (lambda () (decode "#P\"x\"" :format :sexp)))))
    (ok (eq :depth (unsafe-reason
                    (lambda ()
                      (decode (make-string 100000 :initial-element #\() :format :sexp)))))
    (ok (equal '(1 "A") (decode "(1 a)")))
    (ok (eq :null (decode ":null"))))
  (ok (equal '(cl-user::a) (backend-decode (sexp-protocol:make-sexp-backend :safe nil)
                                           "(cl-user::a)"))))

(deftest sexp-load-selects-nothing
  ;; #34: loading sexp-protocol registers :sexp and selects nothing.
  (let ((*serdes-format* :json)
        (*serdes-backend* nil))
    (load (asdf:system-relative-pathname "sexp-protocol" "src/sexp/backend.lisp"))
    (ok (eq :json *serdes-format*))
    (ok (null *serdes-backend*))
    (ok (typep (find-backend :sexp) 'sexp-protocol:sexp-backend))))
