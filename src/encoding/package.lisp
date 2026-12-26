(defpackage #:serdes-protocol/encoding
  (:use #:cl)
  (:import-from #:encoding-protocol
                #:encoding-backend #:encoding-backend-encoding
                #:encoding-backend-pad #:encoding-backend-strict
                #:*encoding-backend* #:*encoding*
                #:encoding-error #:normalize-encoding #:encode #:decode)
  (:export #:rfc4648-serdes-backend
           #:make-rfc4648-serdes-backend
           #:use-rfc4648-serdes-backend))
