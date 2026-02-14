;; Time-locked Deposit Contract with Advanced Features

(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-unlock-height-too-low (err u101))
(define-constant err-deposit-not-found (err u404))
(define-constant err-early-withdrawal (err u105))
(define-constant err-contract-paused (err u107))
(define-constant err-max-deposit-exceeded (err u108))
(define-constant err-insufficient-balance (err u109))
(define-constant err-transfer-failed (err u110))
(define-constant err-invalid-rate (err u111))

(define-data-var paused bool false)
(define-data-var total-deposits uint u0)
(define-data-var max-deposit-per-user uint u1000000000) ;; 1000 STX
(define-data-var early-withdrawal-penalty uint u500) ;; 5% (500/10000)

(define-map deposits
  { owner: principal }
  { 
    amount: uint, 
    unlock-height: uint,
    deposit-height: uint,
    last-compound: uint
  }
)

(define-read-only (get-deposit (owner principal))
  (map-get? deposits { owner: owner })
)

(define-read-only (calculate-interest (owner principal))
  (match (map-get? deposits { owner: owner })
    deposit 
      (let (
            (blocks-staked (- stacks-block-height (get last-compound deposit)))
            (interest-rate u500)
            (interest (/ (* (get amount deposit) interest-rate blocks-staked) u5256000))
           )
        interest
      )
    u0
  )
)

(define-public (lock (amount uint) (unlock-height uint))
  (if (var-get paused)
    (err err-contract-paused)
    (if (<= unlock-height stacks-block-height)
      (err err-unlock-height-too-low)
      ;; Transfer STX to contract
      (match (stx-transfer? amount tx-sender (as-contract tx-sender))
        tx-success
          (let (
                (current (default-to { amount: u0, unlock-height: u0, deposit-height: u0, last-compound: stacks-block-height } 
                          (map-get? deposits { owner: tx-sender })))
               )
            (if (<= (+ (get amount current) amount) (var-get max-deposit-per-user))
              (begin
                (map-set deposits
                  { owner: tx-sender }
                  { 
                    amount: (+ (get amount current) amount), 
                    unlock-height: unlock-height,
                    deposit-height: stacks-block-height,
                    last-compound: stacks-block-height
                  }
                )
                (var-set total-deposits (+ (var-get total-deposits) amount))
                
                (print { event: "deposit-locked", 
                         sender: tx-sender, 
                         amount: amount, 
                         unlock: unlock-height })
                (ok amount)
              )
              (err err-max-deposit-exceeded)
            )
          )
        tx-error
          (err err-insufficient-balance)
      )
    )
  )
)

(define-private (handle-early-withdrawal (deposit {amount: uint, unlock-height: uint, deposit-height: uint, last-compound: uint}))
  (let (
        (penalty (/ (* (get amount deposit) (var-get early-withdrawal-penalty)) u10000))
        (withdrawable (- (get amount deposit) penalty))
       )
    (match (as-contract (stx-transfer? withdrawable tx-sender tx-sender))
      user-tx-success
        (match (as-contract (stx-transfer? penalty tx-sender contract-owner))
          penalty-tx-success
            (begin
              (map-delete deposits { owner: tx-sender })
              (var-set total-deposits (- (var-get total-deposits) (get amount deposit)))
              (print { event: "withdrawal-complete", 
                       sender: tx-sender, 
                       amount: withdrawable,
                       penalty: penalty,
                       type: "early" })
              (ok withdrawable)
            )
          penalty-tx-error
            (err err-transfer-failed)
        )
      user-tx-error
        (err err-transfer-failed)
    )
  )
)

(define-public (withdraw)
  (if (var-get paused)
    (err err-contract-paused)
    (match (map-get? deposits { owner: tx-sender })
      deposit
        (if (>= stacks-block-height (get unlock-height deposit))
            ;; On-time withdrawal - full amount plus interest
            (let (
                  (interest (calculate-interest tx-sender))
                  (total (+ (get amount deposit) interest))
                 )
              (match (as-contract (stx-transfer? total tx-sender tx-sender))
                tx-success
                  (begin
                    (map-delete deposits { owner: tx-sender })
                    (var-set total-deposits (- (var-get total-deposits) (get amount deposit)))
                    (print { event: "withdrawal-complete", 
                             sender: tx-sender, 
                             amount: total,
                             type: "on-time" })
                    (ok total)
                  )
                tx-error
                  (err err-transfer-failed)
              )
            )
            ;; Early withdrawal - apply penalty
            (handle-early-withdrawal deposit)
        )
      (err err-deposit-not-found)
    )
  )
)

(define-public (compound)
  (if (var-get paused)
    (err err-contract-paused)
    (match (map-get? deposits { owner: tx-sender })
      deposit
        (let (
              (interest (calculate-interest tx-sender))
             )
          (if (> interest u0)
            (begin
              (map-set deposits
                { owner: tx-sender }
                { 
                  amount: (+ (get amount deposit) interest), 
                  unlock-height: (get unlock-height deposit),
                  deposit-height: (get deposit-height deposit),
                  last-compound: stacks-block-height
                }
              )
              (print { event: "interest-compounded", 
                       sender: tx-sender, 
                       interest: interest })
              (ok interest)
            )
            (ok u0)
          )
        )
      (err err-deposit-not-found)
    )
  )
)

;; Admin functions
(define-public (set-paused (new-paused bool))
  (if (is-eq tx-sender contract-owner)
    (begin
      (var-set paused new-paused)
      (ok new-paused)
    )
    (err err-unauthorized)
  )
)

(define-public (set-penalty-rate (new-rate uint))
  (if (is-eq tx-sender contract-owner)
    (if (<= new-rate u2000)
      (begin
        (var-set early-withdrawal-penalty new-rate)
        (ok new-rate)
      )
      (err err-invalid-rate)
    )
    (err err-unauthorized)
  )
)

(define-public (set-max-deposit (new-max uint))
  (if (is-eq tx-sender contract-owner)
    (begin
      (var-set max-deposit-per-user new-max)
      (ok new-max)
    )
    (err err-unauthorized)
  )
)

(define-read-only (get-contract-stats)
  {
    total-deposits: (var-get total-deposits),
    paused: (var-get paused),
    penalty-rate: (var-get early-withdrawal-penalty),
    max-deposit: (var-get max-deposit-per-user)
  }
)

(define-read-only (get-user-stats (user principal))
  (match (map-get? deposits { owner: user })
    deposit
      {
        amount: (get amount deposit),
        unlock-height: (get unlock-height deposit),
        deposit-height: (get deposit-height deposit),
        last-compound: (get last-compound deposit),
        pending-interest: (calculate-interest user),
        blocks-remaining: (- (get unlock-height deposit) stacks-block-height),
        can-withdraw: (>= stacks-block-height (get unlock-height deposit))
      }
    {
        amount: u0,
        unlock-height: u0,
        deposit-height: u0,
        last-compound: u0,
        pending-interest: u0,
        blocks-remaining: u0,
        can-withdraw: false
    }
  )
)
