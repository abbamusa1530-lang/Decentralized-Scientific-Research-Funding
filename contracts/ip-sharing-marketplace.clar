;; ip-sharing-marketplace
;; Revenue sharing system for commercialized research outcomes with funders

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_IP_NOT_FOUND (err u301))
(define-constant ERR_IP_ALREADY_EXISTS (err u302))
(define-constant ERR_INVALID_PARAMETERS (err u303))
(define-constant ERR_INSUFFICIENT_REVENUE (err u304))
(define-constant ERR_ALREADY_DISTRIBUTED (err u305))
(define-constant ERR_LICENSE_NOT_FOUND (err u306))
(define-constant ERR_LICENSE_EXPIRED (err u307))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u308))
(define-constant ERR_INVALID_ROYALTY_RATE (err u309))

;; Data Variables
(define-data-var ip-counter uint u0)
(define-data-var license-counter uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points (250/10000)
(define-data-var min-royalty-rate uint u500) ;; 5% minimum royalty rate
(define-data-var max-royalty-rate uint u5000) ;; 50% maximum royalty rate

;; Data Maps
(define-map intellectual-properties
  { ip-id: uint }
  {
    researcher: principal,
    project-id: uint,
    milestone-id: uint,
    title: (string-ascii 256),
    description: (string-ascii 1024),
    ip-type: (string-ascii 64),
    patent-number: (optional (string-ascii 128)),
    creation-date: uint,
    commercialization-status: (string-ascii 32),
    total-revenue: uint,
    distributed-revenue: uint,
    royalty-rate: uint
  }
)

(define-map ip-stakeholders
  { ip-id: uint, stakeholder: principal }
  {
    stake-percentage: uint,
    total-earnings: uint,
    claimed-earnings: uint
  }
)

(define-map ip-licenses
  { license-id: uint }
  {
    ip-id: uint,
    licensee: principal,
    license-type: (string-ascii 64),
    payment-amount: uint,
    duration-blocks: uint,
    start-block: uint,
    end-block: uint,
    exclusive: bool,
    active: bool
  }
)

(define-map revenue-distributions
  { ip-id: uint, distribution-id: uint }
  {
    total-amount: uint,
    platform-fee: uint,
    researcher-share: uint,
    funder-share: uint,
    distributed-at: uint,
    distribution-complete: bool
  }
)

(define-map ip-stakeholder-lists
  { ip-id: uint }
  { stakeholders: (list 500 principal) }
)

(define-map license-revenue
  { license-id: uint }
  {
    total-revenue: uint,
    last-payment: uint,
    payment-count: uint
  }
)

(define-map royalty-pools
  { ip-id: uint }
  {
    total-pool: uint,
    pending-distribution: uint,
    last-distribution: uint
  }
)

;; Private Functions
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u10000)
)

(define-private (calculate-researcher-share (amount uint) (royalty-rate uint))
  (/ (* amount royalty-rate) u10000)
)

(define-private (calculate-funder-share (amount uint) (researcher-share uint) (platform-fee uint))
  (- amount (+ researcher-share platform-fee))
)

(define-private (add-stakeholder-to-list (ip-id uint) (stakeholder principal))
  (match (map-get? ip-stakeholder-lists { ip-id: ip-id })
    existing-stakeholders
    (let (
      (current-list (get stakeholders existing-stakeholders))
    )
      (if (is-none (index-of current-list stakeholder))
        (match (as-max-len? (append current-list stakeholder) u500)
          updated-list
          (begin
            (map-set ip-stakeholder-lists
              { ip-id: ip-id }
              { stakeholders: updated-list }
            )
            true
          )
          false
        )
        true
      )
    )
    (begin
      (map-set ip-stakeholder-lists
        { ip-id: ip-id }
        { stakeholders: (list stakeholder) }
      )
      true
    )
  )
)

(define-private (distribute-to-stakeholder (ip-id uint) (stakeholder principal) (total-funder-share uint))
  (match (map-get? ip-stakeholders { ip-id: ip-id, stakeholder: stakeholder })
    stakeholder-info
    (let (
      (stake-percentage (get stake-percentage stakeholder-info))
      (stakeholder-payment (/ (* total-funder-share stake-percentage) u10000))
      (current-earnings (get total-earnings stakeholder-info))
    )
      (if (> stakeholder-payment u0)
        (begin
          ;; Transfer payment to stakeholder
          (try! (as-contract (stx-transfer? stakeholder-payment tx-sender stakeholder)))
          
          ;; Update stakeholder earnings
          (map-set ip-stakeholders
            { ip-id: ip-id, stakeholder: stakeholder }
            (merge stakeholder-info {
              total-earnings: (+ current-earnings stakeholder-payment),
              claimed-earnings: (+ (get claimed-earnings stakeholder-info) stakeholder-payment)
            })
          )
          (ok stakeholder-payment)
        )
        (ok u0)
      )
    )
    (ok u0)
  )
)

(define-private (is-license-active (license-id uint))
  (match (map-get? ip-licenses { license-id: license-id })
    license-info
    (and
      (get active license-info)
      (< stacks-block-height (get end-block license-info))
      (>= stacks-block-height (get start-block license-info))
    )
    false
  )
)

;; Public Functions
(define-public (register-ip (project-id uint) (milestone-id uint) (title (string-ascii 256)) (description (string-ascii 1024)) (ip-type (string-ascii 64)) (patent-number (optional (string-ascii 128))) (royalty-rate uint))
  (let (
    (ip-id (+ (var-get ip-counter) u1))
    (researcher tx-sender)
    (min-rate (var-get min-royalty-rate))
    (max-rate (var-get max-royalty-rate))
  )
    (if (and 
          (> (len title) u0) 
          (> (len description) u0) 
          (> (len ip-type) u0)
          (>= royalty-rate min-rate)
          (<= royalty-rate max-rate)
        )
      (begin
        (map-set intellectual-properties
          { ip-id: ip-id }
          {
            researcher: researcher,
            project-id: project-id,
            milestone-id: milestone-id,
            title: title,
            description: description,
            ip-type: ip-type,
            patent-number: patent-number,
            creation-date: stacks-block-height,
            commercialization-status: "registered",
            total-revenue: u0,
            distributed-revenue: u0,
            royalty-rate: royalty-rate
          }
        )
        
        ;; Initialize royalty pool
        (map-set royalty-pools
          { ip-id: ip-id }
          {
            total-pool: u0,
            pending-distribution: u0,
            last-distribution: u0
          }
        )
        
        (var-set ip-counter ip-id)
        (ok ip-id)
      )
      ERR_INVALID_PARAMETERS
    )
  )
)

(define-public (add-ip-stakeholder (ip-id uint) (stakeholder principal) (stake-percentage uint))
  (match (map-get? intellectual-properties { ip-id: ip-id })
    ip-info
    (if (is-eq (get researcher ip-info) tx-sender)
      (if (and (> stake-percentage u0) (<= stake-percentage u10000))
        (begin
          (map-set ip-stakeholders
            { ip-id: ip-id, stakeholder: stakeholder }
            {
              stake-percentage: stake-percentage,
              total-earnings: u0,
              claimed-earnings: u0
            }
          )
          (add-stakeholder-to-list ip-id stakeholder)
          (ok true)
        )
        ERR_INVALID_PARAMETERS
      )
      ERR_UNAUTHORIZED
    )
    ERR_IP_NOT_FOUND
  )
)

(define-public (create-license (ip-id uint) (license-type (string-ascii 64)) (payment-amount uint) (duration-blocks uint) (exclusive bool))
  (let (
    (license-id (+ (var-get license-counter) u1))
    (licensee tx-sender)
    (start-block stacks-block-height)
    (end-block (+ stacks-block-height duration-blocks))
  )
    (match (map-get? intellectual-properties { ip-id: ip-id })
      ip-info
      (if (and (> payment-amount u0) (> duration-blocks u0))
        (begin
          ;; Transfer license payment to contract
          (try! (stx-transfer? payment-amount licensee (as-contract tx-sender)))
          
          ;; Create license record
          (map-set ip-licenses
            { license-id: license-id }
            {
              ip-id: ip-id,
              licensee: licensee,
              license-type: license-type,
              payment-amount: payment-amount,
              duration-blocks: duration-blocks,
              start-block: start-block,
              end-block: end-block,
              exclusive: exclusive,
              active: true
            }
          )
          
          ;; Initialize license revenue tracking
          (map-set license-revenue
            { license-id: license-id }
            {
              total-revenue: payment-amount,
              last-payment: payment-amount,
              payment-count: u1
            }
          )
          
          ;; Add to royalty pool for distribution
          (match (map-get? royalty-pools { ip-id: ip-id })
            pool-info
            (map-set royalty-pools
              { ip-id: ip-id }
              (merge pool-info {
                total-pool: (+ (get total-pool pool-info) payment-amount),
                pending-distribution: (+ (get pending-distribution pool-info) payment-amount)
              })
            )
            (map-set royalty-pools
              { ip-id: ip-id }
              {
                total-pool: payment-amount,
                pending-distribution: payment-amount,
                last-distribution: u0
              }
            )
          )
          
          (var-set license-counter license-id)
          (ok license-id)
        )
        ERR_INVALID_PARAMETERS
      )
      ERR_IP_NOT_FOUND
    )
  )
)

(define-public (add-license-revenue (license-id uint) (additional-revenue uint))
  (let (
    (payer tx-sender)
  )
    (match (map-get? ip-licenses { license-id: license-id })
      license-info
      (if (and (is-license-active license-id) (> additional-revenue u0))
        (let (
          (ip-id (get ip-id license-info))
        )
          ;; Transfer additional revenue to contract
          (try! (stx-transfer? additional-revenue payer (as-contract tx-sender)))
          
          ;; Update license revenue
          (match (map-get? license-revenue { license-id: license-id })
            revenue-info
            (map-set license-revenue
              { license-id: license-id }
              (merge revenue-info {
                total-revenue: (+ (get total-revenue revenue-info) additional-revenue),
                last-payment: additional-revenue,
                payment-count: (+ (get payment-count revenue-info) u1)
              })
            )
            (map-set license-revenue
              { license-id: license-id }
              {
                total-revenue: additional-revenue,
                last-payment: additional-revenue,
                payment-count: u1
              }
            )
          )
          
          ;; Add to royalty pool
          (match (map-get? royalty-pools { ip-id: ip-id })
            pool-info
            (map-set royalty-pools
              { ip-id: ip-id }
              (merge pool-info {
                total-pool: (+ (get total-pool pool-info) additional-revenue),
                pending-distribution: (+ (get pending-distribution pool-info) additional-revenue)
              })
            )
            (map-set royalty-pools
              { ip-id: ip-id }
              {
                total-pool: additional-revenue,
                pending-distribution: additional-revenue,
                last-distribution: u0
              }
            )
          )
          
          (ok true)
        )
        ERR_INVALID_PARAMETERS
      )
      ERR_LICENSE_NOT_FOUND
    )
  )
)

(define-public (distribute-royalties (ip-id uint))
  (match (map-get? intellectual-properties { ip-id: ip-id })
    ip-info
    (match (map-get? royalty-pools { ip-id: ip-id })
      pool-info
      (let (
        (pending-amount (get pending-distribution pool-info))
        (platform-fee (calculate-platform-fee pending-amount))
        (royalty-rate (get royalty-rate ip-info))
        (researcher-share (calculate-researcher-share pending-amount royalty-rate))
        (funder-share (calculate-funder-share pending-amount researcher-share platform-fee))
        (researcher (get researcher ip-info))
      )
        (if (> pending-amount u0)
          (begin
            ;; Transfer platform fee to contract owner
            (try! (as-contract (stx-transfer? platform-fee tx-sender CONTRACT_OWNER)))
            
            ;; Transfer researcher share
            (try! (as-contract (stx-transfer? researcher-share tx-sender researcher)))
            
            ;; Distribute to stakeholders based on their stakes
            (match (map-get? ip-stakeholder-lists { ip-id: ip-id })
              stakeholder-list
              (let (
                (stakeholders (get stakeholders stakeholder-list))
              )
                ;; Distribute to each stakeholder (simplified - in production would iterate)
                (if (> (len stakeholders) u0)
                  ;; For simplicity, we'll handle distribution through individual claims
                  (begin
                    ;; Update IP total revenue
                    (map-set intellectual-properties
                      { ip-id: ip-id }
                      (merge ip-info {
                        total-revenue: (+ (get total-revenue ip-info) pending-amount),
                        distributed-revenue: (+ (get distributed-revenue ip-info) pending-amount)
                      })
                    )
                    
                    ;; Update royalty pool
                    (map-set royalty-pools
                      { ip-id: ip-id }
                      (merge pool-info {
                        pending-distribution: u0,
                        last-distribution: pending-amount
                      })
                    )
                    
                    (ok true)
                  )
                  (begin
                    ;; No stakeholders, all funder share goes back to researcher
                    (try! (as-contract (stx-transfer? funder-share tx-sender researcher)))
                    
                    ;; Update records
                    (map-set intellectual-properties
                      { ip-id: ip-id }
                      (merge ip-info {
                        total-revenue: (+ (get total-revenue ip-info) pending-amount),
                        distributed-revenue: (+ (get distributed-revenue ip-info) pending-amount)
                      })
                    )
                    
                    (map-set royalty-pools
                      { ip-id: ip-id }
                      (merge pool-info {
                        pending-distribution: u0,
                        last-distribution: pending-amount
                      })
                    )
                    
                    (ok true)
                  )
                )
              )
              ;; No stakeholder list exists
              (begin
                (try! (as-contract (stx-transfer? funder-share tx-sender researcher)))
                (ok true)
              )
            )
          )
          ERR_INSUFFICIENT_REVENUE
        )
      )
      ERR_IP_NOT_FOUND
    )
    ERR_IP_NOT_FOUND
  )
)

(define-public (claim-stakeholder-earnings (ip-id uint))
  (let (
    (stakeholder tx-sender)
  )
    (match (map-get? ip-stakeholders { ip-id: ip-id, stakeholder: stakeholder })
      stakeholder-info
      (match (map-get? royalty-pools { ip-id: ip-id })
        pool-info
        (let (
          (last-distribution (get last-distribution pool-info))
          (stake-percentage (get stake-percentage stakeholder-info))
          (stakeholder-share (/ (* last-distribution stake-percentage) u10000))
          (unclaimed-earnings (- (get total-earnings stakeholder-info) (get claimed-earnings stakeholder-info)))
        )
          (if (> stakeholder-share u0)
            (begin
              ;; Transfer earnings to stakeholder
              (try! (as-contract (stx-transfer? stakeholder-share tx-sender stakeholder)))
              
              ;; Update claimed earnings
              (map-set ip-stakeholders
                { ip-id: ip-id, stakeholder: stakeholder }
                (merge stakeholder-info {
                  total-earnings: (+ (get total-earnings stakeholder-info) stakeholder-share),
                  claimed-earnings: (+ (get claimed-earnings stakeholder-info) stakeholder-share)
                })
              )
              
              (ok stakeholder-share)
            )
            ERR_INSUFFICIENT_REVENUE
          )
        )
        ERR_IP_NOT_FOUND
      )
      ERR_UNAUTHORIZED
    )
  )
)

(define-public (update-platform-fee (new-fee-rate uint))
  (if (is-eq tx-sender CONTRACT_OWNER)
    (if (<= new-fee-rate u1000) ;; Max 10% fee
      (begin
        (var-set platform-fee-rate new-fee-rate)
        (ok true)
      )
      ERR_INVALID_PARAMETERS
    )
    ERR_UNAUTHORIZED
  )
)

(define-public (update-royalty-limits (new-min-rate uint) (new-max-rate uint))
  (if (is-eq tx-sender CONTRACT_OWNER)
    (if (and (> new-min-rate u0) (< new-max-rate u10000) (< new-min-rate new-max-rate))
      (begin
        (var-set min-royalty-rate new-min-rate)
        (var-set max-royalty-rate new-max-rate)
        (ok true)
      )
      ERR_INVALID_PARAMETERS
    )
    ERR_UNAUTHORIZED
  )
)

;; Read-only Functions
(define-read-only (get-ip (ip-id uint))
  (map-get? intellectual-properties { ip-id: ip-id })
)

(define-read-only (get-ip-stakeholder (ip-id uint) (stakeholder principal))
  (map-get? ip-stakeholders { ip-id: ip-id, stakeholder: stakeholder })
)

(define-read-only (get-license (license-id uint))
  (map-get? ip-licenses { license-id: license-id })
)

(define-read-only (get-license-revenue (license-id uint))
  (map-get? license-revenue { license-id: license-id })
)

(define-read-only (get-royalty-pool (ip-id uint))
  (map-get? royalty-pools { ip-id: ip-id })
)

(define-read-only (get-ip-stakeholders (ip-id uint))
  (map-get? ip-stakeholder-lists { ip-id: ip-id })
)

(define-read-only (get-ip-count)
  (var-get ip-counter)
)

(define-read-only (get-license-count)
  (var-get license-counter)
)

(define-read-only (get-platform-parameters)
  {
    platform-fee-rate: (var-get platform-fee-rate),
    min-royalty-rate: (var-get min-royalty-rate),
    max-royalty-rate: (var-get max-royalty-rate)
  }
)
