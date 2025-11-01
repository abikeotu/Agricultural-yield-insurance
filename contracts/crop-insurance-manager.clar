;; crop-insurance-manager
;; Automated crop insurance platform for assessing damage and triggering payouts

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-invalid-input (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-policy-expired (err u105))
(define-constant err-policy-not-active (err u106))
(define-constant err-insufficient-funds (err u107))
(define-constant err-claim-already-processed (err u108))
(define-constant err-invalid-damage-percentage (err u109))
(define-constant err-premium-not-paid (err u110))

;; Data Variables
(define-data-var policy-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var damage-report-counter uint u0)
(define-data-var total-policies-created uint u0)
(define-data-var total-claims-processed uint u0)
(define-data-var total-payouts uint u0)
(define-data-var contract-paused bool false)

;; Policy Status Constants
(define-constant status-active "active")
(define-constant status-expired "expired")
(define-constant status-claimed "claimed")
(define-constant status-cancelled "cancelled")

;; Data Maps
(define-map policies
  { policy-id: uint }
  {
    farmer: principal,
    coverage-amount: uint,
    premium-amount: uint,
    premium-paid: bool,
    start-block: uint,
    end-block: uint,
    crop-type: (string-ascii 50),
    status: (string-ascii 20),
    risk-level: uint,
    payout-received: uint
  }
)

(define-map damage-reports
  { report-id: uint }
  {
    policy-id: uint,
    reporter: principal,
    damage-percentage: uint,
    damage-type: (string-ascii 50),
    report-block: uint,
    weather-verified: bool,
    satellite-verified: bool,
    verified: bool
  }
)

(define-map claims
  { claim-id: uint }
  {
    policy-id: uint,
    damage-report-id: uint,
    claimant: principal,
    claimed-amount: uint,
    processed: bool,
    approved: bool,
    payout-amount: uint,
    claim-block: uint,
    processed-block: uint
  }
)

(define-map weather-data
  { policy-id: uint, timestamp: uint }
  {
    temperature: int,
    rainfall: uint,
    extreme-event: bool,
    event-type: (string-ascii 50)
  }
)

(define-map farmer-policies
  { farmer: principal }
  { policy-ids: (list 100 uint) }
)

;; Private Functions
(define-private (calculate-payout (coverage uint) (damage-pct uint))
  (/ (* coverage damage-pct) u100)
)

(define-private (is-policy-active (policy-id uint))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) false)))
    (and
      (is-eq (get status policy) status-active)
      (get premium-paid policy)
      (>= block-height (get start-block policy))
      (<= block-height (get end-block policy))
    )
  )
)

(define-private (is-policy-owner (policy-id uint) (caller principal))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) false)))
    (is-eq (get farmer policy) caller)
  )
)

;; Read-only Functions
(define-read-only (get-policy (policy-id uint))
  (ok (map-get? policies { policy-id: policy-id }))
)

(define-read-only (get-claim (claim-id uint))
  (ok (map-get? claims { claim-id: claim-id }))
)

(define-read-only (get-damage-report (report-id uint))
  (ok (map-get? damage-reports { report-id: report-id }))
)

(define-read-only (get-weather-data (policy-id uint) (timestamp uint))
  (ok (map-get? weather-data { policy-id: policy-id, timestamp: timestamp }))
)

(define-read-only (get-farmer-policies (farmer principal))
  (ok (map-get? farmer-policies { farmer: farmer }))
)

(define-read-only (get-contract-stats)
  (ok {
    total-policies: (var-get total-policies-created),
    total-claims: (var-get total-claims-processed),
    total-payouts: (var-get total-payouts),
    contract-paused: (var-get contract-paused)
  })
)

(define-read-only (check-policy-status (policy-id uint))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found)))
    (ok {
      status: (get status policy),
      is-active: (is-policy-active policy-id),
      premium-paid: (get premium-paid policy),
      blocks-remaining: (if (> (get end-block policy) block-height)
        (- (get end-block policy) block-height)
        u0
      )
    })
  )
)

;; Public Functions
(define-public (create-policy (coverage-amount uint) (premium-amount uint) (duration-blocks uint) (crop-type (string-ascii 50)) (risk-level uint))
  (let
    (
      (policy-id (+ (var-get policy-counter) u1))
      (start-block block-height)
      (end-block (+ block-height duration-blocks))
    )
    (asserts! (not (var-get contract-paused)) (err u111))
    (asserts! (> coverage-amount u0) err-invalid-input)
    (asserts! (> premium-amount u0) err-invalid-input)
    (asserts! (> duration-blocks u0) err-invalid-input)
    (asserts! (<= risk-level u100) err-invalid-input)
    
    (map-set policies
      { policy-id: policy-id }
      {
        farmer: tx-sender,
        coverage-amount: coverage-amount,
        premium-amount: premium-amount,
        premium-paid: false,
        start-block: start-block,
        end-block: end-block,
        crop-type: crop-type,
        status: status-active,
        risk-level: risk-level,
        payout-received: u0
      }
    )
    
    ;; Update farmer policies
    (match (map-get? farmer-policies { farmer: tx-sender })
      existing-data
        (map-set farmer-policies
          { farmer: tx-sender }
          { policy-ids: (unwrap-panic (as-max-len? (append (get policy-ids existing-data) policy-id) u100)) }
        )
      (map-set farmer-policies
        { farmer: tx-sender }
        { policy-ids: (list policy-id) }
      )
    )
    
    (var-set policy-counter policy-id)
    (var-set total-policies-created (+ (var-get total-policies-created) u1))
    (ok policy-id)
  )
)

(define-public (pay-premium (policy-id uint))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found)))
    (asserts! (is-eq (get farmer policy) tx-sender) err-unauthorized)
    (asserts! (not (get premium-paid policy)) err-already-exists)
    (asserts! (is-eq (get status policy) status-active) err-policy-not-active)
    
    ;; In production, handle actual STX payment here
    ;; (try! (stx-transfer? (get premium-amount policy) tx-sender (as-contract tx-sender)))
    
    (map-set policies
      { policy-id: policy-id }
      (merge policy { premium-paid: true })
    )
    (ok true)
  )
)

(define-public (report-damage (policy-id uint) (damage-percentage uint) (damage-type (string-ascii 50)))
  (let
    (
      (report-id (+ (var-get damage-report-counter) u1))
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
    )
    (asserts! (not (var-get contract-paused)) (err u111))
    (asserts! (is-eq (get farmer policy) tx-sender) err-unauthorized)
    (asserts! (is-policy-active policy-id) err-policy-not-active)
    (asserts! (<= damage-percentage u100) err-invalid-damage-percentage)
    (asserts! (> damage-percentage u0) err-invalid-damage-percentage)
    
    (map-set damage-reports
      { report-id: report-id }
      {
        policy-id: policy-id,
        reporter: tx-sender,
        damage-percentage: damage-percentage,
        damage-type: damage-type,
        report-block: block-height,
        weather-verified: false,
        satellite-verified: false,
        verified: false
      }
    )
    
    (var-set damage-report-counter report-id)
    (ok report-id)
  )
)

(define-public (verify-weather-conditions (policy-id uint) (timestamp uint) (temperature int) (rainfall uint) (extreme-event bool) (event-type (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set weather-data
      { policy-id: policy-id, timestamp: timestamp }
      {
        temperature: temperature,
        rainfall: rainfall,
        extreme-event: extreme-event,
        event-type: event-type
      }
    )
    (ok true)
  )
)

(define-public (verify-damage-report (report-id uint) (weather-ok bool) (satellite-ok bool))
  (let ((report (unwrap! (map-get? damage-reports { report-id: report-id }) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set damage-reports
      { report-id: report-id }
      (merge report {
        weather-verified: weather-ok,
        satellite-verified: satellite-ok,
        verified: (and weather-ok satellite-ok)
      })
    )
    (ok true)
  )
)

(define-public (process-claim (policy-id uint) (damage-report-id uint))
  (let
    (
      (claim-id (+ (var-get claim-counter) u1))
      (policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found))
      (report (unwrap! (map-get? damage-reports { report-id: damage-report-id }) err-not-found))
      (payout (calculate-payout (get coverage-amount policy) (get damage-percentage report)))
    )
    (asserts! (not (var-get contract-paused)) (err u111))
    (asserts! (is-eq (get farmer policy) tx-sender) err-unauthorized)
    (asserts! (is-policy-active policy-id) err-policy-not-active)
    (asserts! (is-eq (get policy-id report) policy-id) err-invalid-input)
    (asserts! (get verified report) err-unauthorized)
    (asserts! (is-eq (get status policy) status-active) err-policy-not-active)
    
    (map-set claims
      { claim-id: claim-id }
      {
        policy-id: policy-id,
        damage-report-id: damage-report-id,
        claimant: tx-sender,
        claimed-amount: (get coverage-amount policy),
        processed: true,
        approved: true,
        payout-amount: payout,
        claim-block: block-height,
        processed-block: block-height
      }
    )
    
    ;; Update policy status
    (map-set policies
      { policy-id: policy-id }
      (merge policy {
        status: status-claimed,
        payout-received: payout
      })
    )
    
    ;; In production, handle actual STX payout here
    ;; (try! (as-contract (stx-transfer? payout tx-sender (get farmer policy))))
    
    (var-set claim-counter claim-id)
    (var-set total-claims-processed (+ (var-get total-claims-processed) u1))
    (var-set total-payouts (+ (var-get total-payouts) payout))
    (ok { claim-id: claim-id, payout-amount: payout })
  )
)

(define-public (cancel-policy (policy-id uint))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found)))
    (asserts! (is-eq (get farmer policy) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status policy) status-active) err-policy-not-active)
    (asserts! (is-eq (get payout-received policy) u0) err-claim-already-processed)
    
    (map-set policies
      { policy-id: policy-id }
      (merge policy { status: status-cancelled })
    )
    
    ;; In production, handle premium refund if applicable
    (ok true)
  )
)

(define-public (mark-policy-expired (policy-id uint))
  (let ((policy (unwrap! (map-get? policies { policy-id: policy-id }) err-not-found)))
    (asserts! (> block-height (get end-block policy)) err-invalid-input)
    (asserts! (is-eq (get status policy) status-active) err-policy-not-active)
    
    (map-set policies
      { policy-id: policy-id }
      (merge policy { status: status-expired })
    )
    (ok true)
  )
)

;; Admin Functions
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)


;; title: crop-insurance-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

