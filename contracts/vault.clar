(define-map deposits
  { owner: principal }
  { amount: uint, unlock-height: uint }
)

(define-public (lock (unlock-height uint))
  (let (
        (amount (stx-get-transfer-amount))
       )
    (begin
      (map-set deposits
        { owner: tx-sender }
        { amount: amount, unlock-height: unlock-height }
      )
      (ok amount)
    )
  )
)

(define-public (withdraw)
  (match (map-get? deposits { owner: tx-sender })
    deposit
      (if (>= block-height (get unlock-height deposit))
          (begin
            (stx-transfer? (get amount deposit) tx-sender tx-sender)
            (map-delete deposits { owner: tx-sender })
            (ok (get amount deposit))
          )
          (err u100)
      )
    (err u404)
  )
)
