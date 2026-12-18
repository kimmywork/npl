;; (npl money) — Multi-currency exact money arithmetic, ISO 4217 table,
;; custom asset registry, locale-independent parse/format, and conservative allocation.
;;
;; All amounts are stored as exact integer minor units + <currency>.
;; Cross-currency arithmetic raises a catchable <money-error>.
(define-library (npl money)
  (export currency? currency-code currency-exponent currency-kind currency-name
          currency-by-code make-currency register-currency!
          money-error? money-error-kind money-error-message
          money? make-money money-of-decimal
          money-amount-minor money-currency money-currency-code money-scale
          money-add money-sub money-sum money-negate money-abs
          money-compare money=?
          money-mul money-percent
          money-parse money->string money->decimal
          money-allocate money-split)
  (import (scheme base)
          (scheme case-lambda)
          (scheme char)
          (scheme cxr)
          (npl decimal)
          (only (npl thread) make-mutex mutex-lock! mutex-unlock!))
  (begin
    (define-record-type <money-error>
      (make-money-error kind message)
      money-error?
      (kind money-error-kind)
      (message money-error-message))

    (define (raise-money kind msg)
      (raise (make-money-error kind msg)))

    ;; ---- Currency Record & Registry ----
    (define-record-type <currency>
      (%make-currency code exponent kind name builtin?)
      currency?
      (code %currency-code)
      (exponent currency-exponent)
      (kind currency-kind)
      (name currency-name)
      (builtin? currency-builtin?))

    (define (currency-code c)
      (unless (currency? c)
        (error "currency-code: expected currency" c))
      (string-copy (%currency-code c)))

    (define (normalize-code code who)
      (unless (and (string? code) (> (string-length code) 0))
        (error (string-append who ": non-empty currency code string required") code))
      (string-upcase code))

    (define make-currency
      (case-lambda
        ((code exponent) (make-currency code exponent 'custom code))
        ((code exponent kind) (make-currency code exponent kind code))
        ((code exponent kind name)
         (let ((uc (normalize-code code "make-currency")))
           (unless (and (exact-integer? exponent) (>= exponent 0) (<= exponent 30))
             (error "make-currency: exponent must be exact integer in [0, 30]" exponent))
           (unless (symbol? kind)
             (error "make-currency: kind must be a symbol" kind))
           (unless (string? name)
             (error "make-currency: name must be a string" name))
           (%make-currency (string-copy uc) exponent kind (string-copy name) #f)))))

    ;; Active ISO 4217 currency table
    (define iso-4217-table
      '(("AED" 2 "UAE Dirham") ("AFN" 2 "Afghani") ("ALL" 2 "Lek") ("AMD" 2 "Armenian Dram")
        ("AOA" 2 "Kwanza") ("ARS" 2 "Argentine Peso")
        ("AUD" 2 "Australian Dollar") ("AWG" 2 "Aruban Florin") ("AZN" 2 "Azerbaijan Manat")
        ("BAM" 2 "Convertible Mark") ("BBD" 2 "Barbados Dollar") ("BDT" 2 "Taka")
        ("BHD" 3 "Bahraini Dinar") ("BIF" 0 "Burundi Franc")
        ("BMD" 2 "Bermudian Dollar") ("BND" 2 "Brunei Dollar") ("BOB" 2 "Boliviano")
        ("BRL" 2 "Brazilian Real") ("BSD" 2 "Bahamian Dollar") ("BTN" 2 "Ngultrum")
        ("BWP" 2 "Pula") ("BYN" 2 "Belarusian Ruble") ("BZD" 2 "Belize Dollar")
        ("CAD" 2 "Canadian Dollar") ("CDF" 2 "Congolese Franc") ("CHF" 2 "Swiss Franc")
        ("CLF" 4 "Unidad de Fomento") ("CLP" 0 "Chilean Peso") ("CNY" 2 "Yuan Renminbi")
        ("COP" 2 "Colombian Peso") ("CRC" 2 "Costa Rican Colon") ("CUP" 2 "Cuban Peso")
        ("CVE" 2 "Cabo Verde Escudo") ("CZK" 2 "Czech Koruna") ("DJF" 0 "Djibouti Franc")
        ("DKK" 2 "Danish Krone") ("DOP" 2 "Dominican Peso") ("DZD" 2 "Algerian Dinar")
        ("EGP" 2 "Egyptian Pound") ("ERN" 2 "Nakfa") ("ETB" 2 "Ethiopian Birr")
        ("EUR" 2 "Euro") ("FJD" 2 "Fiji Dollar") ("FKP" 2 "Falkland Islands Pound")
        ("GBP" 2 "Pound Sterling") ("GEL" 2 "Lari") ("GHS" 2 "Ghana Cedi")
        ("GIP" 2 "Gibraltar Pound") ("GMD" 2 "Dalasi") ("GNF" 0 "Guinean Franc")
        ("GTQ" 2 "Quetzal") ("GYD" 2 "Guyana Dollar") ("HKD" 2 "Hong Kong Dollar")
        ("HNL" 2 "Lempira") ("HTG" 2 "Gourde") ("HUF" 2 "Forint") ("IDR" 2 "Rupiah")
        ("ILS" 2 "New Israeli Sheqel") ("INR" 2 "Indian Rupee") ("IQD" 3 "Iraqi Dinar")
        ("IRR" 2 "Iranian Rial") ("ISK" 0 "Iceland Krona") ("JMD" 2 "Jamaican Dollar")
        ("JOD" 3 "Jordanian Dinar") ("JPY" 0 "Yen") ("KES" 2 "Kenyan Shilling")
        ("KGS" 2 "Som") ("KHR" 2 "Riel") ("KMF" 0 "Comorian Franc") ("KPW" 2 "North Korean Won")
        ("KRW" 0 "Won") ("KWD" 3 "Kuwaiti Dinar") ("KYD" 2 "Cayman Islands Dollar")
        ("KZT" 2 "Tenge") ("LAK" 2 "Lao Kip") ("LBP" 2 "Lebanese Pound")
        ("LKR" 2 "Sri Lanka Rupee") ("LRD" 2 "Liberian Dollar") ("LSL" 2 "Loti")
        ("LYD" 3 "Libyan Dinar") ("MAD" 2 "Moroccan Dirham") ("MDL" 2 "Moldovan Leu")
        ("MGA" 2 "Malagasy Ariary") ("MKD" 2 "Denar") ("MMK" 2 "Kyat") ("MNT" 2 "Tugrik")
        ("MOP" 2 "Pataca") ("MRU" 2 "Ouguiya") ("MUR" 2 "Mauritius Rupee")
        ("MVR" 2 "Rufiyaa") ("MWK" 2 "Malawi Kwacha") ("MXN" 2 "Mexican Peso")
        ("MYR" 2 "Malaysian Ringgit") ("MZN" 2 "Mozambique Metical") ("NAD" 2 "Namibia Dollar")
        ("NGN" 2 "Naira") ("NIO" 2 "Cordoba Oro") ("NOK" 2 "Norwegian Krone")
        ("NPR" 2 "Nepalese Rupee") ("NZD" 2 "New Zealand Dollar") ("OMR" 3 "Rial Omani")
        ("PAB" 2 "Balboa") ("PEN" 2 "Sol") ("PGK" 2 "Kina") ("PHP" 2 "Philippine Peso")
        ("PKR" 2 "Pakistan Rupee") ("PLN" 2 "Zloty") ("PYG" 0 "Guarani")
        ("QAR" 2 "Qatari Rial") ("RON" 2 "Romanian Leu") ("RSD" 2 "Serbian Dinar")
        ("RUB" 2 "Russian Ruble") ("RWF" 0 "Rwanda Franc") ("SAR" 2 "Saudi Riyal")
        ("SBD" 2 "Solomon Islands Dollar") ("SCR" 2 "Seychelles Rupee") ("SDG" 2 "Sudanese Pound")
        ("SEK" 2 "Swedish Krona") ("SGD" 2 "Singapore Dollar") ("SHP" 2 "Saint Helena Pound")
        ("SLE" 2 "Leone") ("SOS" 2 "Somali Shilling") ("SRD" 2 "Surinam Dollar")
        ("SSP" 2 "South Sudanese Pound") ("STN" 2 "Dobra") ("SVC" 2 "El Salvador Colon")
        ("SYP" 2 "Syrian Pound") ("SZL" 2 "Lilangeni") ("THB" 2 "Baht") ("TJS" 2 "Somoni")
        ("TMT" 2 "Turkmenistan New Manat") ("TND" 3 "Tunisian Dinar") ("TOP" 2 "Pa'anga")
        ("TRY" 2 "Turkish Lira") ("TTD" 2 "Trinidad and Tobago Dollar")
        ("TWD" 2 "New Taiwan Dollar") ("TZS" 2 "Tanzanian Shilling") ("UAH" 2 "Hryvnia")
        ("UGX" 0 "Uganda Shilling") ("USD" 2 "US Dollar") ("UYU" 2 "Peso Uruguayo")
        ("UYW" 4 "Unidad Previsional") ("UZS" 2 "Uzbekistan Sum") ("VED" 2 "Bolivar Soberano")
        ("VND" 0 "Dong") ("VUV" 0 "Vatu") ("WST" 2 "Tala") ("XAF" 0 "CFA Franc BEAC")
        ("XCD" 2 "East Caribbean Dollar") ("XCG" 2 "Caribbean Guilder")
        ("XOF" 0 "CFA Franc BCEAO") ("XPF" 0 "CFP Franc")
        ("YER" 2 "Yemeni Rial") ("ZAR" 2 "Rand") ("ZMW" 2 "Zambian Kwacha") ("ZWG" 2 "Zimbabwe Gold")))

    (define registry-mutex (make-mutex))
    (define registry
      (map (lambda (e)
             (cons (car e) (%make-currency (car e) (cadr e) 'iso4217 (caddr e) #t)))
           iso-4217-table))

    (define (currency-by-code code)
      (let ((uc (normalize-code code "currency-by-code")))
        (mutex-lock! registry-mutex)
        (let* ((entry (assoc uc registry))
               (res (if entry (cdr entry) #f)))
          (mutex-unlock! registry-mutex)
          res)))

    (define (register-currency! cur)
      (unless (currency? cur)
        (error "register-currency!: expected currency" cur))
      (let ((code (currency-code cur)))
        (mutex-lock! registry-mutex)
        (let ((existing (assoc code registry)))
          (cond
            ((and existing (currency-builtin? (cdr existing)))
             (mutex-unlock! registry-mutex)
             (raise-money 'builtin-override
                          (string-append "register-currency!: cannot overwrite built-in ISO 4217 currency " code)))
            (existing
             (set-cdr! existing cur)
             (mutex-unlock! registry-mutex)
             cur)
            (else
             (set! registry (cons (cons code cur) registry))
             (mutex-unlock! registry-mutex)
             cur)))))

    (define (resolve-currency c who)
      (cond
        ((currency? c) c)
        ((string? c)
         (or (currency-by-code c)
             (raise-money 'unknown-currency (string-append who ": unknown currency " c))))
        (else (error (string-append who ": expected currency or code") c))))

    ;; ---- Money Record & Operations ----
    (define-record-type <money>
      (%make-money minor currency)
      money?
      (minor money-amount-minor)
      (currency money-currency))

    (define (make-money minor cur)
      (unless (exact-integer? minor)
        (error "make-money: expected exact integer minor units" minor))
      (%make-money minor (resolve-currency cur "make-money")))

    (define money-of-decimal
      (case-lambda
        ((dec cur) (money-of-decimal dec cur 'unnecessary))
        ((dec cur mode)
         (unless (decimal? dec)
           (error "money-of-decimal: expected decimal" dec))
         (let* ((c (resolve-currency cur "money-of-decimal"))
                (q (decimal-quantize dec (currency-exponent c) mode)))
           (%make-money (decimal-coefficient q) c)))))

    (define (check-money m who)
      (unless (money? m)
        (error (string-append who ": expected money") m)))

    (define (check-same-currency a b who)
      (check-money a who)
      (check-money b who)
      (unless (and (string=? (currency-code (money-currency a))
                             (currency-code (money-currency b)))
                   (= (currency-exponent (money-currency a))
                      (currency-exponent (money-currency b))))
        (raise-money 'currency-mismatch
                     (string-append who ": currency mismatch "
                                    (currency-code (money-currency a)) " vs "
                                    (currency-code (money-currency b))))))

    (define (money-currency-code m)
      (check-money m "money-currency-code")
      (currency-code (money-currency m)))

    (define (money-scale m)
      (check-money m "money-scale")
      (currency-exponent (money-currency m)))

    (define (money-add a b)
      (check-same-currency a b "money-add")
      (%make-money (+ (money-amount-minor a) (money-amount-minor b))
                   (money-currency a)))

    (define (money-sub a b)
      (check-same-currency a b "money-sub")
      (%make-money (- (money-amount-minor a) (money-amount-minor b))
                   (money-currency a)))

    (define money-sum
      (case-lambda
        ((xs)
         (when (null? xs)
           (error "money-sum: empty list requires explicit currency"))
         (let ((first (car xs)))
           (check-money first "money-sum")
           (let loop ((rest (cdr xs)) (acc first))
             (if (null? rest)
                 acc
                 (loop (cdr rest) (money-add acc (car rest)))))))
        ((cur xs)
         (let ((c (resolve-currency cur "money-sum")))
           (let loop ((rest xs) (acc (%make-money 0 c)))
             (if (null? rest)
                 acc
                 (loop (cdr rest) (money-add acc (car rest)))))))))

    (define (money-negate m)
      (check-money m "money-negate")
      (%make-money (- (money-amount-minor m)) (money-currency m)))

    (define (money-abs m)
      (check-money m "money-abs")
      (%make-money (abs (money-amount-minor m)) (money-currency m)))

    (define (money-compare a b)
      (check-same-currency a b "money-compare")
      (let ((ma (money-amount-minor a))
            (mb (money-amount-minor b)))
        (cond ((< ma mb) -1) ((> ma mb) 1) (else 0))))

    (define (money=? a b)
      (= (money-compare a b) 0))

    (define (money->decimal m)
      (check-money m "money->decimal")
      (make-decimal (money-amount-minor m) (currency-exponent (money-currency m))))

    (define money-mul
      (case-lambda
        ((m factor) (money-mul m factor 'half-even))
        ((m factor mode)
         (check-money m "money-mul")
         (let* ((c (money-currency m))
                (exp (currency-exponent c))
                (res-dec
                  (cond
                    ((decimal? factor)
                     (decimal-quantize (decimal-mul (money->decimal m) factor) exp mode))
                    ((and (rational? factor) (exact? factor))
                     (rational->decimal (* (decimal->exact-rational (money->decimal m)) factor) exp mode))
                    (else
                     (error "money-mul: factor must be exact integer, exact rational, or decimal" factor)))))
           (%make-money (decimal-coefficient res-dec) c)))))

    (define money-percent
      (case-lambda
        ((m pct) (money-percent m pct 'half-even))
        ((m pct mode)
         (check-money m "money-percent")
         (let ((factor
                 (cond
                   ((decimal? pct)
                    (/ (decimal->exact-rational pct) 100))
                   ((and (rational? pct) (exact? pct))
                    (/ pct 100))
                   (else
                    (error "money-percent: percent must be exact rational or decimal" pct)))))
           (money-mul m factor mode)))))

    ;; ---- Locale-independent Parse & Format ----
    (define (trim-spaces s)
      (let ((n (string-length s)))
        (let ((start (let loop ((i 0))
                       (if (and (< i n) (char=? (string-ref s i) #\space))
                           (loop (+ i 1))
                           i)))
              (end (let loop ((i n))
                     (if (and (> i 0) (char=? (string-ref s (- i 1)) #\space))
                         (loop (- i 1))
                         i))))
          (if (>= start end) "" (substring s start end)))))

    ;; Validate thousands comma grouping in the integer part only, then remove commas.
    ;; Rejects commas in fractional/exponent parts or malformed groups like "12,34".
    (define (validate-and-strip-commas s)
      (let ((n (string-length s)))
        (define (d? ch) (and (char>=? ch #\0) (char<=? ch #\9)))
        ;; Find end of integer part (before '.' or 'e'/'E')
        (let* ((start (if (and (> n 0)
                               (or (char=? (string-ref s 0) #\+)
                                   (char=? (string-ref s 0) #\-)))
                          1 0))
               (int-end
                 (let loop ((i start))
                   (cond
                     ((>= i n) n)
                     ((or (char=? (string-ref s i) #\.)
                          (char=? (string-ref s i) #\e)
                          (char=? (string-ref s i) #\E))
                      i)
                     (else (loop (+ i 1)))))))
          ;; Reject any comma after integer part
          (do ((i int-end (+ i 1))) ((>= i n))
            (when (char=? (string-ref s i) #\,)
              (error "money-parse: comma not allowed outside integer part" s)))
          ;; Validate comma grouping in [start, int-end) if any comma is present
          (let ((has-comma?
                  (let loop ((i start))
                    (cond
                      ((>= i int-end) #f)
                      ((char=? (string-ref s i) #\,) #t)
                      (else (loop (+ i 1)))))))
            (when has-comma?
              (let loop ((i start) (group-len 0) (first? #t))
                (cond
                  ((>= i int-end)
                   (unless (= group-len 3)
                     (error "money-parse: invalid thousands grouping" s)))
                  ((char=? (string-ref s i) #\,)
                   (unless (if first?
                               (and (>= group-len 1) (<= group-len 3))
                               (= group-len 3))
                     (error "money-parse: invalid thousands grouping" s))
                   (loop (+ i 1) 0 #f))
                  ((d? (string-ref s i))
                   (loop (+ i 1) (+ group-len 1) first?))
                  (else
                   (error "money-parse: invalid character in integer part" s)))))
            (if (not has-comma?)
                s
                (let ((out (open-output-string)))
                  (do ((i 0 (+ i 1))) ((= i n) (get-output-string out))
                    (let ((ch (string-ref s i)))
                      (unless (char=? ch #\,)
                        (write-char ch out))))))))))

    (define (money-parse cur str)
      (unless (string? str)
        (error "money-parse: expected string" str))
      (let* ((c (resolve-currency cur "money-parse"))
             (code (currency-code c))
             (clen (string-length code))
             (s0 (trim-spaces str))
             (s0len (string-length s0))
             ;; Strip optional leading or trailing currency code only at a whitespace boundary
             (s1 (cond
                   ((and (> s0len clen)
                         (char=? (string-ref s0 clen) #\space)
                         (string=? (string-upcase (substring s0 0 clen)) code))
                    (trim-spaces (substring s0 clen s0len)))
                   ((and (> s0len clen)
                         (char=? (string-ref s0 (- s0len clen 1)) #\space)
                         (string=? (string-upcase (substring s0 (- s0len clen) s0len)) code))
                    (trim-spaces (substring s0 0 (- s0len clen))))
                   (else s0)))
             (clean (validate-and-strip-commas s1))
             (dec (string->decimal clean)))
        (money-of-decimal dec c 'unnecessary)))

    (define (insert-thousands-sep int-part)
      (let ((n (string-length int-part)))
        (if (<= n 3)
            int-part
            (let ((out (open-output-string))
                  (first (let ((r (remainder n 3))) (if (= r 0) 3 r))))
              (write-string (substring int-part 0 first) out)
              (let loop ((i first))
                (when (< i n)
                  (write-char #\, out)
                  (write-string (substring int-part i (+ i 3)) out)
                  (loop (+ i 3))))
              (get-output-string out)))))

    (define money->string
      (case-lambda
        ((m) (money->string m #f #f))
        ((m include-code?) (money->string m include-code? #f))
        ((m include-code? group?)
         (check-money m "money->string")
         (let* ((raw (decimal->string (money->decimal m)))
                (neg? (and (> (string-length raw) 0) (char=? (string-ref raw 0) #\-)))
                (unsigned (if neg? (substring raw 1 (string-length raw)) raw))
                (formatted
                  (if (not group?)
                      raw
                      (let ((dot (let loop ((i 0))
                                   (cond ((= i (string-length unsigned)) #f)
                                         ((char=? (string-ref unsigned i) #\.) i)
                                         (else (loop (+ i 1)))))))
                        (string-append
                          (if neg? "-" "")
                          (if dot
                              (string-append (insert-thousands-sep (substring unsigned 0 dot))
                                             (substring unsigned dot (string-length unsigned)))
                              (insert-thousands-sep unsigned)))))))
           (if include-code?
               (string-append (money-currency-code m) " " formatted)
               formatted)))))

    ;; ---- Conservative Allocation (Largest Remainder, deterministic tie-break) ----
    (define (money-allocate m weights)
      (check-money m "money-allocate")
      (unless (and (list? weights) (not (null? weights)))
        (error "money-allocate: non-empty weight list required" weights))
      (let ((total-weight 0))
        (for-each
          (lambda (w)
            (unless (and (rational? w) (exact? w) (>= w 0))
              (error "money-allocate: weights must be non-negative exact rationals/integers" w))
            (set! total-weight (+ total-weight w)))
          weights)
        (when (= total-weight 0)
          (error "money-allocate: sum of weights must be positive" weights))
        (let* ((minor (money-amount-minor m))
               (neg? (< minor 0))
               (mag (if neg? (- minor) minor))
               (cur (money-currency m))
               (n (length weights))
               (shares (make-vector n 0))
               (rems (make-vector n 0))
               (allocated 0))
          ;; Compute floor share and exact remainder for each index
          (let loop ((ws weights) (i 0))
            (unless (null? ws)
              (let* ((exact-share (* mag (/ (car ws) total-weight)))
                     (fl (floor exact-share))
                     (rm (- exact-share fl)))
                (vector-set! shares i fl)
                (vector-set! rems i rm)
                (set! allocated (+ allocated fl))
                (loop (cdr ws) (+ i 1)))))
          ;; Distribute leftover units by largest remainder, tie-breaking by lowest index
          (let ((leftover (- mag allocated)))
            (let ((indices (let build ((i 0) (acc '()))
                             (if (= i n) (reverse acc) (build (+ i 1) (cons i acc))))))
              ;; Simple insertion sort descending by remainder, ascending by index
              (define (rem-better? i j)
                (let ((ri (vector-ref rems i))
                      (rj (vector-ref rems j)))
                  (or (> ri rj) (and (= ri rj) (< i j)))))
              (define (sort-idx xs)
                (let loop ((rest xs) (sorted '()))
                  (if (null? rest)
                      sorted
                      (let ((x (car rest)))
                        (loop (cdr rest)
                              (let ins ((s sorted))
                                (cond ((null? s) (list x))
                                      ((rem-better? x (car s)) (cons x s))
                                      (else (cons (car s) (ins (cdr s)))))))))))
              (let dloop ((ord (sort-idx indices)) (rem leftover))
                (when (> rem 0)
                  (let ((idx (car ord)))
                    (vector-set! shares idx (+ (vector-ref shares idx) 1))
                    (dloop (cdr ord) (- rem 1)))))))
          (let build ((i 0) (acc '()))
            (if (= i n)
                (reverse acc)
                (let ((v (vector-ref shares i)))
                  (build (+ i 1)
                         (cons (%make-money (if neg? (- v) v) cur) acc))))))))

    (define (money-split m n)
      (check-money m "money-split")
      (unless (and (exact-integer? n) (> n 0))
        (error "money-split: positive integer count required" n))
      (let ((ws (let loop ((i 0) (acc '()))
                  (if (= i n) acc (loop (+ i 1) (cons 1 acc))))))
        (money-allocate m ws)))))
