(defpackage #:sexp-protocol
  (:use #:cl #:serdes-protocol)
  (:export #:sexp-backend
           #:make-sexp-backend
           #:use-sexp-backend
           #:safe-read-sexp
           #:sexp-unsafe-syntax
           #:sexp-unsafe-syntax-reason
           #:sexp-limit-error
           #:sexp-limit-error-limit
           #:sexp-limit-error-value
           #:*sexp-max-length*))

(in-package #:sexp-protocol)
