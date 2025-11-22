;; title: property-tax-registry
;; version: 1.0.0
;; summary: Stores property values, tax rates, and billing cycles
;; description: Central registry for managing property records, tax rates, and billing information

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-value (err u103))
(define-constant err-unauthorized (err u104))

;; Billing cycle types
(define-constant cycle-monthly u1)
(define-constant cycle-quarterly u2)
(define-constant cycle-annually u3)

;; Data Variables
(define-data-var global-tax-rate uint u250) ;; 2.5% = 250 basis points
(define-data-var total-properties uint u0)
(define-data-var administrator principal contract-owner)

;; Data Maps
;; Property registry storing all property information
(define-map properties
  { property-id: uint }
  {
    owner: principal,
    assessed-value: uint,
    tax-rate: uint,
    billing-cycle: uint,
    registration-date: uint,
    last-updated: uint,
    active: bool
  }
)

;; Track property ownership for quick lookups
(define-map owner-properties
  { owner: principal, property-id: uint }
  { exists: bool }
)

;; Tax rate history for auditing
(define-map tax-rate-history
  { property-id: uint, timestamp: uint }
  { rate: uint, updated-by: principal }
)

;; Billing cycle configurations
(define-map billing-cycles
  { cycle-type: uint }
  { 
    name: (string-ascii 20),
    frequency-days: uint,
    active: bool
  }
)

;; Authorization map for administrators
(define-map authorized-admins
  { admin: principal }
  { authorized: bool, granted-at: uint }
)

;; Private Functions

;; Check if caller is owner or authorized admin
(define-private (is-authorized (caller principal))
  (or 
    (is-eq caller contract-owner)
    (default-to false (get authorized (map-get? authorized-admins { admin: caller })))
  )
)

;; Validate property value
(define-private (is-valid-value (value uint))
  (and (> value u0) (< value u1000000000000))
)

;; Validate tax rate (0-10000 basis points = 0-100%)
(define-private (is-valid-tax-rate (rate uint))
  (<= rate u10000)
)

;; Validate billing cycle
(define-private (is-valid-cycle (cycle uint))
  (or (is-eq cycle cycle-monthly)
      (is-eq cycle cycle-quarterly)
      (is-eq cycle cycle-annually))
)

;; Public Functions

;; Initialize billing cycles (called once)
(define-public (initialize-billing-cycles)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set billing-cycles { cycle-type: cycle-monthly }
      { name: "Monthly", frequency-days: u30, active: true })
    (map-set billing-cycles { cycle-type: cycle-quarterly }
      { name: "Quarterly", frequency-days: u90, active: true })
    (map-set billing-cycles { cycle-type: cycle-annually }
      { name: "Annually", frequency-days: u365, active: true })
    (ok true)
  )
)

;; Register a new property
(define-public (register-property (property-id uint) (assessed-value uint) (owner principal) (billing-cycle uint))
  (let
    (
      (existing-property (map-get? properties { property-id: property-id }))
      (current-time stacks-block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-none existing-property) err-already-exists)
    (asserts! (is-valid-value assessed-value) err-invalid-value)
    (asserts! (is-valid-cycle billing-cycle) err-invalid-value)
    
    ;; Create property record
    (map-set properties
      { property-id: property-id }
      {
        owner: owner,
        assessed-value: assessed-value,
        tax-rate: (var-get global-tax-rate),
        billing-cycle: billing-cycle,
        registration-date: current-time,
        last-updated: current-time,
        active: true
      }
    )
    
    ;; Link property to owner
    (map-set owner-properties
      { owner: owner, property-id: property-id }
      { exists: true }
    )
    
    ;; Record initial tax rate
    (map-set tax-rate-history
      { property-id: property-id, timestamp: current-time }
      { rate: (var-get global-tax-rate), updated-by: tx-sender }
    )
    
    ;; Increment total properties
    (var-set total-properties (+ (var-get total-properties) u1))
    
    (ok property-id)
  )
)

;; Update property assessed value
(define-public (update-property-value (property-id uint) (new-value uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
      (current-time stacks-block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-valid-value new-value) err-invalid-value)
    
    (map-set properties
      { property-id: property-id }
      (merge property { 
        assessed-value: new-value,
        last-updated: current-time
      })
    )
    
    (ok true)
  )
)

;; Update property tax rate
(define-public (update-property-tax-rate (property-id uint) (new-rate uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
      (current-time stacks-block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    (asserts! (is-valid-tax-rate new-rate) err-invalid-value)
    
    ;; Update property
    (map-set properties
      { property-id: property-id }
      (merge property { 
        tax-rate: new-rate,
        last-updated: current-time
      })
    )
    
    ;; Record rate change in history
    (map-set tax-rate-history
      { property-id: property-id, timestamp: current-time }
      { rate: new-rate, updated-by: tx-sender }
    )
    
    (ok true)
  )
)

;; Update global tax rate
(define-public (set-global-tax-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-valid-tax-rate new-rate) err-invalid-value)
    (var-set global-tax-rate new-rate)
    (ok true)
  )
)

;; Deactivate a property
(define-public (deactivate-property (property-id uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
      (current-time stacks-block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    (map-set properties
      { property-id: property-id }
      (merge property { 
        active: false,
        last-updated: current-time
      })
    )
    
    (ok true)
  )
)

;; Reactivate a property
(define-public (reactivate-property (property-id uint))
  (let
    (
      (property (unwrap! (map-get? properties { property-id: property-id }) err-not-found))
      (current-time stacks-block-height)
    )
    (asserts! (is-authorized tx-sender) err-unauthorized)
    
    (map-set properties
      { property-id: property-id }
      (merge property { 
        active: true,
        last-updated: current-time
      })
    )
    
    (ok true)
  )
)

;; Grant admin authorization
(define-public (grant-admin (admin principal))
  (let
    (
      (current-time stacks-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-admins
      { admin: admin }
      { authorized: true, granted-at: current-time }
    )
    (ok true)
  )
)

;; Revoke admin authorization
(define-public (revoke-admin (admin principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete authorized-admins { admin: admin })
    (ok true)
  )
)

;; Read-Only Functions

;; Get property details
(define-read-only (get-property-details (property-id uint))
  (ok (map-get? properties { property-id: property-id }))
)

;; Get property owner
(define-read-only (get-property-owner (property-id uint))
  (ok (get owner (unwrap! (map-get? properties { property-id: property-id }) err-not-found)))
)

;; Get property assessed value
(define-read-only (get-property-value (property-id uint))
  (ok (get assessed-value (unwrap! (map-get? properties { property-id: property-id }) err-not-found)))
)

;; Get property tax rate
(define-read-only (get-property-tax-rate (property-id uint))
  (ok (get tax-rate (unwrap! (map-get? properties { property-id: property-id }) err-not-found)))
)

;; Get property billing cycle
(define-read-only (get-property-billing-cycle (property-id uint))
  (ok (get billing-cycle (unwrap! (map-get? properties { property-id: property-id }) err-not-found)))
)

;; Check if property is active
(define-read-only (is-property-active (property-id uint))
  (ok (get active (unwrap! (map-get? properties { property-id: property-id }) err-not-found)))
)

;; Get global tax rate
(define-read-only (get-global-tax-rate)
  (ok (var-get global-tax-rate))
)

;; Get total properties
(define-read-only (get-total-properties)
  (ok (var-get total-properties))
)

;; Check if owner has property
(define-read-only (owner-has-property (owner principal) (property-id uint))
  (ok (default-to false (get exists (map-get? owner-properties { owner: owner, property-id: property-id }))))
)

;; Get billing cycle info
(define-read-only (get-billing-cycle-info (cycle-type uint))
  (ok (map-get? billing-cycles { cycle-type: cycle-type }))
)

;; Check if admin is authorized
(define-read-only (is-admin-authorized (admin principal))
  (ok (is-authorized admin))
)

;; Get tax rate history
(define-read-only (get-tax-rate-at-time (property-id uint) (timestamp uint))
  (ok (map-get? tax-rate-history { property-id: property-id, timestamp: timestamp }))
)

