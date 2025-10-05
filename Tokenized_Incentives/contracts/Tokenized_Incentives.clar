;; Tokenized Incentives for Contributors
;; A smart contract for rewarding contributors with tokens based on their contributions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-contributor-not-found (err u104))
(define-constant err-already-claimed (err u105))
(define-constant err-invalid-period (err u106))
(define-constant err-transfer-failed (err u107))

;; Token configuration
(define-fungible-token contribution-token)
(define-data-var token-name (string-ascii 32) "ContribToken")
(define-data-var token-symbol (string-ascii 10) "CTK")
(define-data-var token-decimals uint u6)
(define-data-var total-supply uint u0)

;; Reward configuration
(define-data-var base-reward-per-contribution uint u100000000) ;; 100 tokens (with 6 decimals)
(define-data-var reward-multiplier uint u100) ;; 1.00x (percentage basis)
(define-data-var min-contribution-threshold uint u1)

;; Period management (using sequential periods instead of block heights)
(define-data-var current-period uint u1)
(define-data-var period-start-time uint u0)
(define-data-var period-duration uint u604800) ;; 7 days in seconds

;; Contributor data
(define-map contributors 
  principal 
  {
    total-contributions: uint,
    total-earned: uint,
    reputation-score: uint,
    active: bool,
    registration-period: uint
  }
)

;; Contribution tracking per period
(define-map period-contributions 
  {contributor: principal, period: uint}
  {
    contributions: uint,
    earned: uint,
    claimed: bool
  }
)

;; Period statistics
(define-map period-stats
  uint
  {
    total-contributions: uint,
    total-contributors: uint,
    total-rewards-distributed: uint
  }
)

;; Authorized reviewers who can approve contributions
(define-map authorized-reviewers principal bool)

;; Contribution records for audit trail
(define-map contribution-records
  uint
  {
    contributor: principal,
    amount: uint,
    period: uint,
    timestamp: uint,
    approved-by: principal,
    description: (string-utf8 256)
  }
)

(define-data-var contribution-counter uint u0)

;; Read-only functions

(define-read-only (get-name)
  (ok (var-get token-name))
)

(define-read-only (get-symbol)
  (ok (var-get token-symbol))
)

(define-read-only (get-decimals)
  (ok (var-get token-decimals))
)

(define-read-only (get-total-supply)
  (ok (var-get total-supply))
)

(define-read-only (get-balance (account principal))
  (ok (ft-get-balance contribution-token account))
)

(define-read-only (get-contributor-info (contributor principal))
  (ok (map-get? contributors contributor))
)

(define-read-only (get-period-contributions (contributor principal) (period uint))
  (ok (map-get? period-contributions {contributor: contributor, period: period}))
)

(define-read-only (get-current-period)
  (ok (var-get current-period))
)

(define-read-only (get-period-stats (period uint))
  (ok (map-get? period-stats period))
)

(define-read-only (is-authorized-reviewer (reviewer principal))
  (ok (default-to false (map-get? authorized-reviewers reviewer)))
)

(define-read-only (get-contribution-record (record-id uint))
  (ok (map-get? contribution-records record-id))
)

(define-read-only (calculate-reward (contributions uint) (reputation uint))
  (let
    (
      (base-reward (var-get base-reward-per-contribution))
      (multiplier (var-get reward-multiplier))
      (reputation-bonus (/ (* reputation u10) u100)) ;; 10% per reputation point
    )
    (ok (/ (* (* contributions base-reward) (+ multiplier reputation-bonus)) u100))
  )
)

;; Administrative functions

(define-public (initialize (initial-supply uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (var-get total-supply) u0) (err u108)) ;; Already initialized
    (try! (ft-mint? contribution-token initial-supply contract-owner))
    (var-set total-supply initial-supply)
    (var-set period-start-time u0)
    (ok true)
  )
)

(define-public (add-authorized-reviewer (reviewer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-reviewers reviewer true))
  )
)

(define-public (remove-authorized-reviewer (reviewer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-delete authorized-reviewers reviewer))
  )
)

(define-public (update-reward-config (base-reward uint) (multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set base-reward-per-contribution base-reward)
    (var-set reward-multiplier multiplier)
    (ok true)
  )
)

(define-public (advance-period)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (let
      (
        (current (var-get current-period))
      )
      (var-set current-period (+ current u1))
      (var-set period-start-time u0)
      (ok (var-get current-period))
    )
  )
)

;; Contributor functions

(define-public (register-contributor)
  (let
    (
      (caller tx-sender)
      (current (var-get current-period))
    )
    (ok (map-set contributors caller {
      total-contributions: u0,
      total-earned: u0,
      reputation-score: u0,
      active: true,
      registration-period: current
    }))
  )
)

(define-public (record-contribution (contributor principal) (amount uint) (description (string-utf8 256)))
  (let
    (
      (caller tx-sender)
      (current-p (var-get current-period))
      (counter (var-get contribution-counter))
      (new-counter (+ counter u1))
      (contributor-data (unwrap! (map-get? contributors contributor) err-contributor-not-found))
      (period-data (default-to 
        {contributions: u0, earned: u0, claimed: false}
        (map-get? period-contributions {contributor: contributor, period: current-p})
      ))
      (period-stat (default-to
        {total-contributions: u0, total-contributors: u0, total-rewards-distributed: u0}
        (map-get? period-stats current-p)
      ))
    )
    (asserts! (or (is-eq caller contract-owner) 
                  (default-to false (map-get? authorized-reviewers caller))) 
              err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Record contribution
    (map-set contribution-records new-counter {
      contributor: contributor,
      amount: amount,
      period: current-p,
      timestamp: u0,
      approved-by: caller,
      description: description
    })
    
    ;; Update contributor data
    (map-set contributors contributor (merge contributor-data {
      total-contributions: (+ (get total-contributions contributor-data) amount)
    }))
    
    ;; Update period contributions
    (map-set period-contributions 
      {contributor: contributor, period: current-p}
      (merge period-data {
        contributions: (+ (get contributions period-data) amount)
      })
    )
    
    ;; Update period stats
    (map-set period-stats current-p (merge period-stat {
      total-contributions: (+ (get total-contributions period-stat) amount)
    }))
    
    (var-set contribution-counter new-counter)
    (ok new-counter)
  )
)

(define-public (claim-rewards (period uint))
  (let
    (
      (caller tx-sender)
      (contributor-data (unwrap! (map-get? contributors caller) err-contributor-not-found))
      (period-data (unwrap! (map-get? period-contributions {contributor: caller, period: period}) err-invalid-period))
      (reward (unwrap! (calculate-reward 
        (get contributions period-data) 
        (get reputation-score contributor-data)) 
        err-invalid-amount))
    )
    (asserts! (not (get claimed period-data)) err-already-claimed)
    (asserts! (>= (get contributions period-data) (var-get min-contribution-threshold)) err-invalid-amount)
    
    ;; Transfer rewards
    (try! (as-contract (ft-transfer? contribution-token reward tx-sender caller)))
    
    ;; Update period data
    (map-set period-contributions 
      {contributor: caller, period: period}
      (merge period-data {
        earned: reward,
        claimed: true
      })
    )
    
    ;; Update contributor total earned
    (map-set contributors caller (merge contributor-data {
      total-earned: (+ (get total-earned contributor-data) reward)
    }))
    
    (ok reward)
  )
)

(define-public (update-reputation (contributor principal) (new-score uint))
  (let
    (
      (contributor-data (unwrap! (map-get? contributors contributor) err-contributor-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set contributors contributor (merge contributor-data {
      reputation-score: new-score
    })))
  )
)

;; Transfer function
(define-public (transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
  (begin
    (asserts! (is-eq tx-sender sender) err-not-authorized)
    (try! (ft-transfer? contribution-token amount sender recipient))
    (match memo to-print (print to-print) 0x)
    (ok true)
  )
)

;; Mint additional tokens (owner only)
(define-public (mint (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (try! (ft-mint? contribution-token amount recipient))
    (var-set total-supply (+ (var-get total-supply) amount))
    (ok true)
  )
)