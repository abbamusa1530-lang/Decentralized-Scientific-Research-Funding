;; funding-release-controller
;; Gradual funding release based on completed milestones and community voting

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_PROJECT_NOT_FOUND (err u201))
(define-constant ERR_MILESTONE_NOT_FOUND (err u202))
(define-constant ERR_INSUFFICIENT_FUNDS (err u203))
(define-constant ERR_ALREADY_VOTED (err u204))
(define-constant ERR_VOTING_PERIOD_ENDED (err u205))
(define-constant ERR_INVALID_PARAMETERS (err u206))
(define-constant ERR_MILESTONE_NOT_COMPLETED (err u207))
(define-constant ERR_FUNDS_ALREADY_RELEASED (err u208))
(define-constant ERR_PROJECT_CANCELLED (err u209))

;; Data Variables
(define-data-var project-counter uint u0)
(define-data-var voting-period-blocks uint u144) ;; ~24 hours at 10 min blocks
(define-data-var min-vote-threshold uint u10)

;; Data Maps
(define-map funding-projects
  { project-id: uint }
  {
    researcher: principal,
    title: (string-ascii 256),
    description: (string-ascii 1024),
    total-funding-goal: uint,
    total-raised: uint,
    milestone-count: uint,
    funds-released: uint,
    status: (string-ascii 32),
    created-at: uint,
    deadline: uint
  }
)

(define-map project-milestones
  { project-id: uint, milestone-index: uint }
  {
    milestone-id: uint,
    funding-amount: uint,
    voting-start: (optional uint),
    voting-end: (optional uint),
    approval-votes: uint,
    rejection-votes: uint,
    released: bool
  }
)

(define-map project-contributions
  { project-id: uint, contributor: principal }
  { amount: uint, contributed-at: uint }
)

(define-map milestone-votes
  { project-id: uint, milestone-index: uint, voter: principal }
  {
    vote: bool,
    weight: uint,
    voted-at: uint
  }
)

(define-map contributor-stakes
  { project-id: uint, contributor: principal }
  { stake-percentage: uint }
)

(define-map project-contributors
  { project-id: uint }
  { contributors: (list 500 principal) }
)

(define-map escrow-balances
  { project-id: uint }
  { balance: uint }
)

;; Private Functions
(define-private (calculate-stake-percentage (contribution uint) (total-funding uint))
  (if (> total-funding u0)
    (/ (* contribution u10000) total-funding) ;; Multiply by 10000 for precision
    u0
  )
)

(define-private (is-project-contributor (project-id uint) (contributor principal))
  (is-some (map-get? project-contributions { project-id: project-id, contributor: contributor }))
)

(define-private (get-voter-weight (project-id uint) (voter principal))
  (match (map-get? contributor-stakes { project-id: project-id, contributor: voter })
    stake-info (get stake-percentage stake-info)
    u0
  )
)

(define-private (update-voting-counts (project-id uint) (milestone-index uint) (vote bool) (weight uint))
  (match (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
    milestone-info
    (let (
      (current-approval (get approval-votes milestone-info))
      (current-rejection (get rejection-votes milestone-info))
      (new-approval (if vote (+ current-approval weight) current-approval))
      (new-rejection (if vote current-rejection (+ current-rejection weight)))
    )
      (map-set project-milestones
        { project-id: project-id, milestone-index: milestone-index }
        (merge milestone-info {
          approval-votes: new-approval,
          rejection-votes: new-rejection
        })
      )
      true
    )
    false
  )
)

(define-private (check-milestone-approval (project-id uint) (milestone-index uint))
  (match (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
    milestone-info
    (let (
      (approval-votes (get approval-votes milestone-info))
      (rejection-votes (get rejection-votes milestone-info))
      (threshold (var-get min-vote-threshold))
    )
      (if (>= approval-votes (* threshold u100)) ;; Adjusted for precision
        (some true)
        (if (>= rejection-votes (* threshold u100))
          (some false)
          none
        )
      )
    )
    none
  )
)

(define-private (add-contributor-to-list (project-id uint) (contributor principal))
  (match (map-get? project-contributors { project-id: project-id })
    existing-contributors
    (let (
      (current-list (get contributors existing-contributors))
    )
      (if (is-none (index-of current-list contributor))
        (match (as-max-len? (append current-list contributor) u500)
          updated-list
          (begin
            (map-set project-contributors
              { project-id: project-id }
              { contributors: updated-list }
            )
            true
          )
          false
        )
        true
      )
    )
    (begin
      (map-set project-contributors
        { project-id: project-id }
        { contributors: (list contributor) }
      )
      true
    )
  )
)

;; Public Functions
(define-public (create-funding-project (title (string-ascii 256)) (description (string-ascii 1024)) (funding-goal uint) (milestone-count uint) (deadline uint))
  (let (
    (project-id (+ (var-get project-counter) u1))
    (researcher tx-sender)
  )
    (if (and (> (len title) u0) (> (len description) u0) (> funding-goal u0) (> milestone-count u0) (> deadline stacks-block-height))
      (begin
        (map-set funding-projects
          { project-id: project-id }
          {
            researcher: researcher,
            title: title,
            description: description,
            total-funding-goal: funding-goal,
            total-raised: u0,
            milestone-count: milestone-count,
            funds-released: u0,
            status: "funding",
            created-at: stacks-block-height,
            deadline: deadline
          }
        )
        (map-set escrow-balances
          { project-id: project-id }
          { balance: u0 }
        )
        (var-set project-counter project-id)
        (ok project-id)
      )
      ERR_INVALID_PARAMETERS
    )
  )
)

(define-public (contribute-to-project (project-id uint) (amount uint))
  (let (
    (contributor tx-sender)
  )
    (match (map-get? funding-projects { project-id: project-id })
      project-info
      (if (and (is-eq (get status project-info) "funding") (< stacks-block-height (get deadline project-info)) (> amount u0))
        (begin
          ;; Transfer STX to escrow
          (try! (stx-transfer? amount contributor (as-contract tx-sender)))
          
          ;; Update project funding
          (let (
            (current-raised (get total-raised project-info))
            (new-total (+ current-raised amount))
          )
            (map-set funding-projects
              { project-id: project-id }
              (merge project-info { total-raised: new-total })
            )
            
            ;; Update escrow balance
            (match (map-get? escrow-balances { project-id: project-id })
              escrow-info
              (map-set escrow-balances
                { project-id: project-id }
                { balance: (+ (get balance escrow-info) amount) }
              )
              (map-set escrow-balances
                { project-id: project-id }
                { balance: amount }
              )
            )
            
            ;; Record contribution
            (match (map-get? project-contributions { project-id: project-id, contributor: contributor })
              existing-contribution
              (map-set project-contributions
                { project-id: project-id, contributor: contributor }
                { amount: (+ (get amount existing-contribution) amount), contributed-at: (get contributed-at existing-contribution) }
              )
              (map-set project-contributions
                { project-id: project-id, contributor: contributor }
                { amount: amount, contributed-at: stacks-block-height }
              )
            )
            
            ;; Update stake percentage
            (let (
              (total-contribution (match (map-get? project-contributions { project-id: project-id, contributor: contributor })
                contrib-info (get amount contrib-info)
                amount
              ))
              (stake-pct (calculate-stake-percentage total-contribution new-total))
            )
              (map-set contributor-stakes
                { project-id: project-id, contributor: contributor }
                { stake-percentage: stake-pct }
              )
              
              ;; Add contributor to list
              (add-contributor-to-list project-id contributor)
              
              (ok true)
            )
          )
        )
        ERR_INVALID_PARAMETERS
      )
      ERR_PROJECT_NOT_FOUND
    )
  )
)

(define-public (set-milestone-funding (project-id uint) (milestone-index uint) (milestone-id uint) (funding-amount uint))
  (match (map-get? funding-projects { project-id: project-id })
    project-info
    (if (is-eq (get researcher project-info) tx-sender)
      (if (< milestone-index (get milestone-count project-info))
        (begin
          (map-set project-milestones
            { project-id: project-id, milestone-index: milestone-index }
            {
              milestone-id: milestone-id,
              funding-amount: funding-amount,
              voting-start: none,
              voting-end: none,
              approval-votes: u0,
              rejection-votes: u0,
              released: false
            }
          )
          (ok true)
        )
        ERR_INVALID_PARAMETERS
      )
      ERR_UNAUTHORIZED
    )
    ERR_PROJECT_NOT_FOUND
  )
)

(define-public (initiate-milestone-voting (project-id uint) (milestone-index uint))
  (match (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
    milestone-info
    (match (map-get? funding-projects { project-id: project-id })
      project-info
      (if (is-eq (get researcher project-info) tx-sender)
        (if (is-none (get voting-start milestone-info))
          (let (
            (voting-start-block stacks-block-height)
            (voting-end-block (+ stacks-block-height (var-get voting-period-blocks)))
          )
            (map-set project-milestones
              { project-id: project-id, milestone-index: milestone-index }
              (merge milestone-info {
                voting-start: (some voting-start-block),
                voting-end: (some voting-end-block)
              })
            )
            (ok true)
          )
          ERR_INVALID_PARAMETERS
        )
        ERR_UNAUTHORIZED
      )
      ERR_PROJECT_NOT_FOUND
    )
    ERR_MILESTONE_NOT_FOUND
  )
)

(define-public (vote-on-milestone (project-id uint) (milestone-index uint) (vote bool))
  (let (
    (voter tx-sender)
    (voter-weight (get-voter-weight project-id voter))
  )
    (if (> voter-weight u0)
      (if (is-none (map-get? milestone-votes { project-id: project-id, milestone-index: milestone-index, voter: voter }))
        (match (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
          milestone-info
          (match (get voting-end milestone-info)
            voting-end
            (if (< stacks-block-height voting-end)
              (begin
                (map-set milestone-votes
                  { project-id: project-id, milestone-index: milestone-index, voter: voter }
                  {
                    vote: vote,
                    weight: voter-weight,
                    voted-at: stacks-block-height
                  }
                )
                (update-voting-counts project-id milestone-index vote voter-weight)
                (ok true)
              )
              ERR_VOTING_PERIOD_ENDED
            )
            ERR_INVALID_PARAMETERS
          )
          ERR_MILESTONE_NOT_FOUND
        )
        ERR_ALREADY_VOTED
      )
      ERR_UNAUTHORIZED
    )
  )
)

(define-public (release-milestone-funds (project-id uint) (milestone-index uint))
  (match (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
    milestone-info
    (match (map-get? funding-projects { project-id: project-id })
      project-info
      (if (is-eq (get researcher project-info) tx-sender)
        (if (not (get released milestone-info))
          (match (check-milestone-approval project-id milestone-index)
            approval-result
            (if approval-result
              (let (
                (funding-amount (get funding-amount milestone-info))
                (current-released (get funds-released project-info))
              )
                (match (map-get? escrow-balances { project-id: project-id })
                  escrow-info
                  (if (>= (get balance escrow-info) funding-amount)
                    (begin
                      ;; Transfer funds to researcher
                      (try! (as-contract (stx-transfer? funding-amount tx-sender (get researcher project-info))))
                      
                      ;; Update milestone as released
                      (map-set project-milestones
                        { project-id: project-id, milestone-index: milestone-index }
                        (merge milestone-info { released: true })
                      )
                      
                      ;; Update project funds released
                      (map-set funding-projects
                        { project-id: project-id }
                        (merge project-info { funds-released: (+ current-released funding-amount) })
                      )
                      
                      ;; Update escrow balance
                      (map-set escrow-balances
                        { project-id: project-id }
                        { balance: (- (get balance escrow-info) funding-amount) }
                      )
                      
                      (ok true)
                    )
                    ERR_INSUFFICIENT_FUNDS
                  )
                  ERR_INSUFFICIENT_FUNDS
                )
              )
              ERR_MILESTONE_NOT_COMPLETED
            )
            ERR_MILESTONE_NOT_COMPLETED
          )
          ERR_FUNDS_ALREADY_RELEASED
        )
        ERR_UNAUTHORIZED
      )
      ERR_PROJECT_NOT_FOUND
    )
    ERR_MILESTONE_NOT_FOUND
  )
)

(define-public (update-voting-parameters (new-period uint) (new-threshold uint))
  (if (is-eq tx-sender CONTRACT_OWNER)
    (if (and (> new-period u0) (> new-threshold u0) (<= new-threshold u100))
      (begin
        (var-set voting-period-blocks new-period)
        (var-set min-vote-threshold new-threshold)
        (ok true)
      )
      ERR_INVALID_PARAMETERS
    )
    ERR_UNAUTHORIZED
  )
)

;; Read-only Functions
(define-read-only (get-project (project-id uint))
  (map-get? funding-projects { project-id: project-id })
)

(define-read-only (get-project-milestone (project-id uint) (milestone-index uint))
  (map-get? project-milestones { project-id: project-id, milestone-index: milestone-index })
)

(define-read-only (get-contribution (project-id uint) (contributor principal))
  (map-get? project-contributions { project-id: project-id, contributor: contributor })
)

(define-read-only (get-milestone-vote (project-id uint) (milestone-index uint) (voter principal))
  (map-get? milestone-votes { project-id: project-id, milestone-index: milestone-index, voter: voter })
)

(define-read-only (get-contributor-stake (project-id uint) (contributor principal))
  (map-get? contributor-stakes { project-id: project-id, contributor: contributor })
)

(define-read-only (get-project-contributors (project-id uint))
  (map-get? project-contributors { project-id: project-id })
)

(define-read-only (get-escrow-balance (project-id uint))
  (map-get? escrow-balances { project-id: project-id })
)

(define-read-only (get-project-count)
  (var-get project-counter)
)

(define-read-only (get-voting-parameters)
  {
    voting-period: (var-get voting-period-blocks),
    min-threshold: (var-get min-vote-threshold)
  }
)
