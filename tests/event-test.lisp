(in-package #:serdes-protocol/tests)

;;;; Event parser scoping: WITH-EVENT-PARSER (#16), parser cleanup (#17).
;;;; A probe backend: one :value event per line. It owns the stream it opens
;;;; for a pathname or string SOURCE, never a caller-supplied stream.

(defclass probe-backend (serdes-backend) ())

(defclass probe-parser (serdes-event-parser)
  ((stream :initarg :stream :reader probe-stream)
   (owned :initarg :owned :reader probe-owned-p)
   (closes :initform 0 :accessor probe-closes)))

(defvar *probe* nil "The last probe parser made.")

(defvar *probe-limits* nil
  "(MAX-DEPTH MAX-STRING-LENGTH) of the last probe parser made.")

(defmethod backend-make-event-parser ((backend probe-backend) source
                                      &key max-depth max-string-length)
  (setf *probe-limits* (list max-depth max-string-length))
  (multiple-value-bind (stream owned)
      (etypecase source
        (pathname (values (open source :direction :input) t))
        (string (values (make-string-input-stream source) t))
        (stream (values source nil)))
    (setf *probe* (make-instance 'probe-parser :backend backend :source source
                                               :stream stream :owned owned))))

(defmethod parse-next-event ((parser probe-parser))
  (let ((line (read-line (probe-stream parser) nil nil)))
    (if line (values :value line) (values nil nil))))

(defmethod close-event-parser ((parser probe-parser))
  (incf (probe-closes parser))
  (when (probe-owned-p parser)
    (close (probe-stream parser)))
  (call-next-method))

(register-format :probe-events (make-instance 'probe-backend))

(defun %closed-p (parser)
  (not (open-stream-p (probe-stream parser))))

(defmacro with-probe-file ((path content) &body body)
  `(uiop:with-temporary-file (:pathname ,path :type "txt"
                              :stream out :direction :output)
     (write-string ,content out)
     :close-stream
     ,@body))

;;; #16

(deftest with-event-parser-default-format
  (let ((*serdes-format* :probe-events)
        (*serdes-backend* (find-backend :probe-events)))
    (ok (equal '(:value "a")
               (with-event-parser (p (format nil "a~%b"))
                 (multiple-value-list (parse-next-event p)))))))

(deftest with-event-parser-format-evaluated-once
  (let ((calls 0))
    (ok (equal '(:value "a")
               (with-event-parser (p "a" :format (progn (incf calls) :probe-events))
                 (multiple-value-list (parse-next-event p)))))
    (ok (= 1 calls))))

(deftest with-event-parser-returns-body-values
  (ok (equal '(1 2)
             (multiple-value-list
              (with-event-parser (p "a" :format :probe-events)
                (declare (ignorable p))
                (values 1 2))))))

(deftest event-limits-reach-the-backend
  ;; #35 (12): WITH-EVENT-PARSER and MAP-EVENTS pass the limits on.
  (with-event-parser (p "a" :format :probe-events :max-depth 2 :max-string-length 7)
    (declare (ignorable p))
    (ok (equal '(2 7) *probe-limits*)))
  (with-event-parser (p "a" :format :probe-events)
    (declare (ignorable p))
    (ok (equal '(nil nil) *probe-limits*)))
  (map-events (lambda (event value) (declare (ignore event value)))
              "a" :format :probe-events :max-depth 3 :max-string-length 9)
  (ok (equal '(3 9) *probe-limits*)))

;;; #17

(deftest close-event-parser-default-is-a-no-op
  (let ((parser (make-instance 'serdes-event-parser)))
    (ok (null (close-event-parser parser)))
    (ok (null (close-event-parser parser)))))

(deftest with-event-parser-closes-on-exit
  (with-probe-file (path (format nil "a~%b~%"))
    (with-event-parser (p path :format :probe-events)
      (ok (eq :value (parse-next-event p))))
    (ok (%closed-p *probe*))
    (ok (= 1 (probe-closes *probe*)))
    (block early
      (with-event-parser (p path :format :probe-events)
        (parse-next-event p)
        (return-from early)))
    (ok (%closed-p *probe*))
    (ok (= 1 (probe-closes *probe*)))))

(deftest map-events-closes-owned-file-at-eof
  (with-probe-file (path (format nil "a~%b~%"))
    (let ((seen '()))
      (map-events (lambda (event value) (push (list event value) seen))
                  path :format :probe-events)
      (ok (equal '((:value "b") (:value "a")) seen))
      (ok (%closed-p *probe*))
      (ok (= 1 (probe-closes *probe*))))))

(deftest map-events-closes-owned-file-on-early-exit
  (with-probe-file (path (format nil "a~%b~%"))
    (ok (signals (map-events (lambda (event value)
                               (declare (ignore event value))
                               (error "callback failed"))
                             path :format :probe-events)
                 'simple-error))
    (ok (%closed-p *probe*))
    (ok (= 1 (probe-closes *probe*)))
    (block early
      (map-events (lambda (event value)
                    (declare (ignore event value))
                    (return-from early))
                  path :format :probe-events))
    (ok (%closed-p *probe*))
    (ok (= 1 (probe-closes *probe*)))))

(deftest map-events-leaves-caller-stream-open
  (with-input-from-string (in (format nil "a~%b~%"))
    (map-events (lambda (event value) (declare (ignore event value)))
                in :format :probe-events)
    (ok (open-stream-p in))
    (ok (= 1 (probe-closes *probe*))))
  (with-input-from-string (in (format nil "a~%b~%"))
    (block early
      (map-events (lambda (event value)
                    (declare (ignore event value))
                    (return-from early))
                  in :format :probe-events))
    (ok (open-stream-p in))
    (ok (= 1 (probe-closes *probe*)))
    (ok (equal "b" (read-line in)))))
