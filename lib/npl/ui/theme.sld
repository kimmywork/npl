; (npl ui theme) — Design Tokens & Dark/Light Theme System.
;
; Uses SRFI 226 (npl control parameters) for scoped theme injection and a
; reactive theme signal for instantaneous top-level dark/light switching.
(define-library (npl ui theme)
  (export dark-theme light-theme
          current-theme theme-signal theme-token
          with-theme set-theme! toggle-theme!)
  (import (except (scheme base) make-parameter)
          (npl control parameters)
          (npl ui signal))
  (begin
    (define dark-theme
      '((name . dark)
        (bg . #x11111BFF)
        (surface . #x1E1E2EFF)
        (surface-alt . #x262639FF)
        (surface-hover . #x313244FF)
        (surface-active . #x45475AFF)
        (border . #x45475AFF)
        (border-focus . #x89B4FAFF)
        (accent . #x3B82F6FF)
        (accent-hover . #x60A5FAFF)
        (accent-text . #xFFFFFFFF)
        (text . #xCDD6F4FF)
        (text-muted . #x9399B2FF)
        (danger . #xF38BA8FF)
        (success . #xA6E3A1FF)
        (warning . #xF9E2AFFF)
        (selection . #x3B82F666)
        (radius-sm . 4.0)
        (radius-md . 8.0)
        (radius-lg . 12.0)
        (font-sm . 12.0)
        (font-md . 14.0)
        (font-lg . 18.0)))

    (define light-theme
      '((name . light)
        (bg . #xF8FAFCFF)
        (surface . #xFFFFFFFF)
        (surface-alt . #xF1F5F9FF)
        (surface-hover . #xE2E8F0FF)
        (surface-active . #xCBD5E1FF)
        (border . #xCBD5E1FF)
        (border-focus . #x2563EBFF)
        (accent . #x2563EBFF)
        (accent-hover . #x3B82F6FF)
        (accent-text . #xFFFFFFFF)
        (text . #x0F172AFF)
        (text-muted . #x64748BFF)
        (danger . #xDC2626FF)
        (success . #x16A34AFF)
        (warning . #xD97706FF)
        (selection . #x2563EB44)
        (radius-sm . 4.0)
        (radius-md . 8.0)
        (radius-lg . 12.0)
        (font-sm . 12.0)
        (font-md . 14.0)
        (font-lg . 18.0)))

    (define theme-signal (make-signal dark-theme))
    (define current-theme (make-parameter #f))

    (define (active-theme)
      (let ((scoped (current-theme)))
        (if scoped scoped (signal-get theme-signal))))

    (define (theme-token key . opt-default)
      (let* ((th (active-theme))
             (pair (assq key th)))
        (if pair
            (cdr pair)
            (if (null? opt-default) 0 (car opt-default)))))

    (define (with-theme theme thunk)
      (parameterize ((current-theme theme))
        (thunk)))

    (define (set-theme! theme)
      (signal-set! theme-signal theme))

    (define (toggle-theme!)
      (let ((cur (untrack (lambda () (signal-get theme-signal)))))
        (signal-set! theme-signal
                     (if (eq? (cdr (assq 'name cur)) 'dark)
                         light-theme
                         dark-theme))))))
