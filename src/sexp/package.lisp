(defpackage #:sexp-protocol
  (:use #:cl #:serdes-protocol)
  (:export #:sexp-backend
           #:make-sexp-backend
           #:use-sexp-backend
           #:safe-read-sexp
           #:sexp-unsafe-syntax
           #:sexp-unsafe-syntax-reason))

(in-package #:sexp-protocol)
