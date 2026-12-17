(defsystem "sexp-protocol"
  :version "0.6.0"
  :description "S-expression backend for serdes-protocol"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "serdes-protocol" "0.3.0")
               "encoding-protocol"
               (:version "eclector" "0.12.0"))
  :serial t
  :pathname "src/sexp"
  :components ((:file "package")
               (:file "backend")
               (:file "safe-read")))
