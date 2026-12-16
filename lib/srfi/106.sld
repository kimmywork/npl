;; (srfi 106) — Basic Socket Interface, re-exported from (npl net socket).
(define-library (srfi 106)
  (export make-client-socket
          make-server-socket
          socket?
          socket-merge-flags
          socket-purge-flags
          socket-accept
          socket-send
          socket-recv
          socket-shutdown
          socket-close
          socket-input-port
          socket-output-port
          call-with-socket
          *af-unspec*
          *af-inet*
          *af-inet6*
          *sock-stream*
          *sock-dgram*
          *ai-canonname*
          *ai-numerichost*
          *ai-v4mapped*
          *ai-all*
          *ai-addrconfig*
          *ipproto-ip*
          *ipproto-tcp*
          *ipproto-udp*
          *msg-peek*
          *msg-oob*
          *msg-waitall*
          *shut-rd*
          *shut-wr*
          *shut-rdwr*
          address-family
          address-info
          socket-domain
          ip-protocol
          message-type
          shutdown-method)
  (import (npl net socket)))
