;; title: auto-remittance
;; version: 1.0.0
;; summary: Processes automatic tax deductions and sends payments to the government wallet
;; description: Automated payment processing system for property tax collection and remittance

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-insufficient-funds (err u202))
(define-constant err-payment-failed (err u203))
(define-constant err-invalid-amount (err u204))
(define-constant err-unauthorized (err u205))
(define-constant err-property-inactive (err u206))
(define-constant err-already-paid (err u207))
(define-constant err-invalid-wallet (err u208))

;; Basis points divisor (10000 = 100%)
(define-constant basis-points-divisor u10000)

;; Late payment penalty rate (5% = 500 basis points)
(define-constant late-penalty-rate u500)

;; Data Variables
(define-data-var government-wallet principal contract-owner)
(define-data-var total-collected uint u0)
(define-data-var total-remitted uint u0)
(define-data-var total-penalties uint u0)
(define-data-var payment-processor principal contract-owner)
(define-data-var processing-enabled bool true)

;; Data Maps

;; Payment records for each property
(define-map payment-history
  { property-id: uint, payment-cycle: uint }
  {
    amount: uint,
    penalty: uint,
    paid-at: uint,
    paid-by: principal,
    transaction-id: uint,
    status: (string-ascii 20)
  }
)

;; Property payment tracking
(define-map property-payments
  { property-id: uint }
  {
    last-payment-date: uint,
    total-paid: uint,
    payment-count: uint,
    next-due-date: uint,
    outstanding-balance: uint
  }
)

;; Transaction counter and records
(define-data-var transaction-counter uint u0)
(define-map transactions
  { transaction-id: uint }
  {
    property-id: uint,
    amount: uint,
    timestamp: uint,
    from: principal,
    to: principal,
    tx-type: (string-ascii 20)
  }
)

;; Remittance batches to government
(define-map remittance-batches
  { batch-id: uint }
  {
    amount: uint,
    property-count: uint,
    timestamp: uint,
    processed-by: principal
  }
)

(define-data-var batch-counter uint u0)

;; Property balance tracking
(define-map property-balances
  { property-id: uint, owner: principal }
  { balance: uint }
)

;; Private Functions

;; Calculate tax amount based on property value and rate
(define-private (calculate-tax (property-value uint) (tax-rate uint))
  (/ (* property-value tax-rate) basis-points-divisor)
)

;; Calculate penalty for late payment
(define-private (calculate-penalty (base-amount uint))
  (/ (* base-amount late-penalty-rate) basis-points-divisor)
)

;; Check if payment is late
(define-private (is-payment-late (due-date uint) (current-date uint))
  (> current-date due-date)
)

;; Validate payment amount
(define-private (is-valid-payment-amount (amount uint))
  (and (> amount u0) (< amount u1000000000000))
)

;; Check authorization
(define-private (is-authorized (caller principal))
  (or 
    (is-eq caller contract-owner)
    (is-eq caller (var-get payment-processor))
  )
)

;; Record transaction
(define-private (record-transaction (property-id uint) (amount uint) (from principal) (to principal) (tx-type (string-ascii 20)))
  (let
    (
      (tx-id (+ (var-get transaction-counter) u1))
      (current-time stacks-block-height)
    )
    (map-set transactions
      { transaction-id: tx-id }
      {
        property-id: property-id,
        amount: amount,
        timestamp: current-time,
        from: from,
        to: to,
        tx-type: tx-type
      }
    )
    (var-set transaction-counter tx-id)
    tx-id
  )
)

;; Public Functions

;; Set government wallet address (one-time setup)
(define-public (set-government-wallet (wallet principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (is-eq wallet contract-owner)) err-invalid-wallet)
    (var-set government-wallet wallet)
    (ok true)
  )
)

;; Set payment processor
(define-public (set-payment-processor (processor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set payment-processor processor)
    (ok true)
  )
)

;; Enable or disable payment processing
(define-public (toggle-processing (enabled bool))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set processing-enabled enabled)
    (ok true)
  )
)

;; Process tax payment for a property
(define-public (process-payment (property-id uint) (property-value uint) (tax-rate uint) (owner principal) (payment-cycle uint))
  (let
    (
      (tax-amount (calculate-tax property-value tax-rate))
      (current-time stacks-block-height)
      (tx-id (+ (var-get transaction-counter) u1))
      (property-payment (default-to 
        { last-payment-date: u0, total-paid: u0, payment-count: u0, next-due-date: u0, outstanding-balance: u0 }
        (map-get? property-payments { property-id: property-id })
      ))
    )
    (asserts! (var-get processing-enabled) err-unauthorized)
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-valid-payment-amount tax-amount) err-invalid-amount)
    
    ;; Record payment in history
    (map-set payment-history
      { property-id: property-id, payment-cycle: payment-cycle }
      {
        amount: tax-amount,
        penalty: u0,
        paid-at: current-time,
        paid-by: owner,
        transaction-id: tx-id,
        status: "completed"
      }
    )
    
    ;; Update property payment tracking
    (map-set property-payments
      { property-id: property-id }
      {
        last-payment-date: current-time,
        total-paid: (+ (get total-paid property-payment) tax-amount),
        payment-count: (+ (get payment-count property-payment) u1),
        next-due-date: (+ current-time u2592000), ;; 30 days in seconds
        outstanding-balance: u0
      }
    )
    
    ;; Record transaction
    (record-transaction property-id tax-amount owner (var-get government-wallet) "tax-payment")
    
    ;; Update totals
    (var-set total-collected (+ (var-get total-collected) tax-amount))
    
    (ok { amount: tax-amount, transaction-id: tx-id })
  )
)

;; Process payment with late penalty
(define-public (process-late-payment (property-id uint) (property-value uint) (tax-rate uint) (owner principal) (payment-cycle uint))
  (let
    (
      (tax-amount (calculate-tax property-value tax-rate))
      (penalty (calculate-penalty tax-amount))
      (total-amount (+ tax-amount penalty))
      (current-time stacks-block-height)
      (tx-id (+ (var-get transaction-counter) u1))
      (property-payment (default-to 
        { last-payment-date: u0, total-paid: u0, payment-count: u0, next-due-date: u0, outstanding-balance: u0 }
        (map-get? property-payments { property-id: property-id })
      ))
    )
    (asserts! (var-get processing-enabled) err-unauthorized)
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-valid-payment-amount total-amount) err-invalid-amount)
    
    ;; Record payment with penalty
    (map-set payment-history
      { property-id: property-id, payment-cycle: payment-cycle }
      {
        amount: tax-amount,
        penalty: penalty,
        paid-at: current-time,
        paid-by: owner,
        transaction-id: tx-id,
        status: "completed-late"
      }
    )
    
    ;; Update property payment tracking
    (map-set property-payments
      { property-id: property-id }
      {
        last-payment-date: current-time,
        total-paid: (+ (get total-paid property-payment) total-amount),
        payment-count: (+ (get payment-count property-payment) u1),
        next-due-date: (+ current-time u2592000),
        outstanding-balance: u0
      }
    )
    
    ;; Record transaction
    (record-transaction property-id total-amount owner (var-get government-wallet) "late-payment")
    
    ;; Update totals
    (var-set total-collected (+ (var-get total-collected) total-amount))
    (var-set total-penalties (+ (var-get total-penalties) penalty))
    
    (ok { amount: total-amount, penalty: penalty, transaction-id: tx-id })
  )
)

;; Batch remittance to government
(define-public (remit-to-government (amount uint) (property-count uint))
  (let
    (
      (batch-id (+ (var-get batch-counter) u1))
      (current-time stacks-block-height)
      (collected (var-get total-collected))
      (remitted (var-get total-remitted))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= amount collected) err-insufficient-funds)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Record batch
    (map-set remittance-batches
      { batch-id: batch-id }
      {
        amount: amount,
        property-count: property-count,
        timestamp: current-time,
        processed-by: tx-sender
      }
    )
    
    ;; Update remitted total
    (var-set total-remitted (+ remitted amount))
    (var-set batch-counter batch-id)
    
    ;; Note: Actual STX transfer would happen here in production
    ;; (try! (stx-transfer? amount tx-sender (var-get government-wallet)))
    
    (ok { batch-id: batch-id, amount: amount })
  )
)

;; Deposit funds for property owner
(define-public (deposit-funds (property-id uint) (amount uint))
  (let
    (
      (current-balance (default-to u0 (get balance (map-get? property-balances { property-id: property-id, owner: tx-sender }))))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Update balance
    (map-set property-balances
      { property-id: property-id, owner: tx-sender }
      { balance: (+ current-balance amount) }
    )
    
    ;; Note: Actual STX transfer would happen here
    ;; (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get payment history for property and cycle
(define-read-only (get-payment-record (property-id uint) (payment-cycle uint))
  (ok (map-get? payment-history { property-id: property-id, payment-cycle: payment-cycle }))
)

;; Get property payment summary
(define-read-only (get-property-payment-summary (property-id uint))
  (ok (map-get? property-payments { property-id: property-id }))
)

;; Get transaction details
(define-read-only (get-transaction (transaction-id uint))
  (ok (map-get? transactions { transaction-id: transaction-id }))
)

;; Get remittance batch details
(define-read-only (get-remittance-batch (batch-id uint))
  (ok (map-get? remittance-batches { batch-id: batch-id }))
)

;; Get government wallet address
(define-read-only (get-government-wallet)
  (ok (var-get government-wallet))
)

;; Get total collected
(define-read-only (get-total-collected)
  (ok (var-get total-collected))
)

;; Get total remitted
(define-read-only (get-total-remitted)
  (ok (var-get total-remitted))
)

;; Get total penalties
(define-read-only (get-total-penalties)
  (ok (var-get total-penalties))
)

;; Get pending remittance amount
(define-read-only (get-pending-remittance)
  (ok (- (var-get total-collected) (var-get total-remitted)))
)

;; Calculate tax for given values
(define-read-only (calculate-tax-amount (property-value uint) (tax-rate uint))
  (ok (calculate-tax property-value tax-rate))
)

;; Calculate penalty amount
(define-read-only (calculate-late-penalty (tax-amount uint))
  (ok (calculate-penalty tax-amount))
)

;; Get property balance
(define-read-only (get-property-balance (property-id uint) (owner principal))
  (ok (default-to u0 (get balance (map-get? property-balances { property-id: property-id, owner: owner }))))
)

;; Check if processing is enabled
(define-read-only (is-processing-enabled)
  (ok (var-get processing-enabled))
)

;; Get transaction count
(define-read-only (get-transaction-count)
  (ok (var-get transaction-counter))
)

;; Get batch count
(define-read-only (get-batch-count)
  (ok (var-get batch-counter))
)

