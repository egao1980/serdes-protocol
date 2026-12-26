(defsystem "serdes-protocol"
  :version "0.7.0"
  :description "CLOS serialization protocol for cl-stack — whole-value + Gray/JSONL/events"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("encoding-protocol" "trivial-gray-streams")
  :properties (:cl-repo (:ci (:with ("sexp-protocol"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "conditions")
               (:file "protocol")
               (:file "streams"))
  :in-order-to ((test-op (test-op "serdes-protocol/tests"))))

(defsystem "serdes-protocol/encoding"
  :version "0.7.0"
  :description "encoding-protocol's transfer encodings (Base16/32/64, quoted-printable, RLE, HTML) as serdes-protocol formats"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("serdes-protocol" "encoding-protocol")
  :serial t
  :pathname "src/encoding"
  :components ((:file "package")
               (:file "backend")))

(defsystem "serdes-protocol/tests"
  :depends-on ("serdes-protocol" "serdes-protocol/encoding" "encoding-protocol"
               "sexp-protocol" (:version "rove" "0.15.1")
               (:version "rove-fixtures" "0.1.2") (:version "concurrency-protocol" "0.1.0"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "serdes-test")
               (:file "sexp-test")
               (:file "sexp-safe-test")
               (:file "stream-test")
               (:file "serdes11-test")
               (:file "event-test")
               (:file "refs-partial-test")
               (:file "encoding-test"))
  :perform (test-op (o c)
                    (unless (symbol-call :rove :run c)
                      (error "tests failed for ~A" (component-name c)))))
