;; research-milestone-tracker
;; Automated verification of research milestones using publication and peer review data

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_MILESTONE_NOT_FOUND (err u101))
(define-constant ERR_MILESTONE_ALREADY_EXISTS (err u102))
(define-constant ERR_INVALID_MILESTONE_STATUS (err u103))
(define-constant ERR_INSUFFICIENT_REVIEWERS (err u104))
(define-constant ERR_ALREADY_REVIEWED (err u105))
(define-constant ERR_INVALID_PARAMETERS (err u106))

;; Data Variables
(define-data-var milestone-counter uint u0)
(define-data-var min-reviewers uint u3)

;; Data Maps
(define-map milestones
  { milestone-id: uint }
  {
    researcher: principal,
    title: (string-ascii 256),
    description: (string-ascii 1024),
    target-completion: uint,
    status: (string-ascii 32),
    evidence-hash: (optional (string-ascii 64)),
    created-at: uint,
    completed-at: (optional uint),
    approval-count: uint,
    rejection-count: uint
  }
)

(define-map milestone-reviews
  { milestone-id: uint, reviewer: principal }
  {
    approved: bool,
    review-comment: (string-ascii 512),
    reviewed-at: uint
  }
)

(define-map researcher-milestones
  { researcher: principal }
  { milestone-ids: (list 100 uint) }
)

(define-map authorized-reviewers
  { reviewer: principal }
  { authorized: bool, expertise-area: (string-ascii 128) }
)

(define-map milestone-publications
  { milestone-id: uint }
  {
    publication-title: (string-ascii 256),
    journal-name: (string-ascii 128),
    doi: (string-ascii 128),
    publication-date: uint
  }
)

;; Private Functions
(define-private (is-authorized-reviewer (reviewer principal))
  (match (map-get? authorized-reviewers { reviewer: reviewer })
    reviewer-data (get authorized reviewer-data)
    false
  )
)

(define-private (get-milestone-status (milestone-id uint))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone (get status milestone)
    "not-found"
  )
)

(define-private (update-milestone-counts (milestone-id uint) (approved bool))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone
    (let (
      (current-approval (get approval-count milestone))
      (current-rejection (get rejection-count milestone))
      (new-approval (if approved (+ current-approval u1) current-approval))
      (new-rejection (if approved current-rejection (+ current-rejection u1)))
    )
      (map-set milestones
        { milestone-id: milestone-id }
        (merge milestone {
          approval-count: new-approval,
          rejection-count: new-rejection
        })
      )
      true
    )
    false
  )
)

(define-private (check-milestone-completion (milestone-id uint))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone
    (let (
      (approval-count (get approval-count milestone))
      (rejection-count (get rejection-count milestone))
      (min-required (var-get min-reviewers))
    )
      (if (>= approval-count min-required)
        (begin
          (map-set milestones
            { milestone-id: milestone-id }
            (merge milestone {
              status: "completed",
              completed-at: (some stacks-block-height)
            })
          )
          true
        )
        (if (>= rejection-count min-required)
          (begin
            (map-set milestones
              { milestone-id: milestone-id }
              (merge milestone { status: "rejected" })
            )
            true
          )
          false
        )
      )
    )
    false
  )
)

;; Public Functions
(define-public (register-milestone (title (string-ascii 256)) (description (string-ascii 1024)) (target-completion uint))
  (let (
    (milestone-id (+ (var-get milestone-counter) u1))
    (researcher tx-sender)
  )
    (if (and (> (len title) u0) (> (len description) u0) (> target-completion stacks-block-height))
      (begin
        (map-set milestones
          { milestone-id: milestone-id }
          {
            researcher: researcher,
            title: title,
            description: description,
            target-completion: target-completion,
            status: "pending",
            evidence-hash: none,
            created-at: stacks-block-height,
            completed-at: none,
            approval-count: u0,
            rejection-count: u0
          }
        )
        (match (map-get? researcher-milestones { researcher: researcher })
          existing-milestones
          (map-set researcher-milestones
            { researcher: researcher }
            { milestone-ids: (unwrap! (as-max-len? (append (get milestone-ids existing-milestones) milestone-id) u100) ERR_INVALID_PARAMETERS) }
          )
          (map-set researcher-milestones
            { researcher: researcher }
            { milestone-ids: (list milestone-id) }
          )
        )
        (var-set milestone-counter milestone-id)
        (ok milestone-id)
      )
      ERR_INVALID_PARAMETERS
    )
  )
)

(define-public (submit-evidence (milestone-id uint) (evidence-hash (string-ascii 64)))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone
    (if (is-eq (get researcher milestone) tx-sender)
      (if (is-eq (get status milestone) "pending")
        (begin
          (map-set milestones
            { milestone-id: milestone-id }
            (merge milestone {
              evidence-hash: (some evidence-hash),
              status: "under-review"
            })
          )
          (ok true)
        )
        ERR_INVALID_MILESTONE_STATUS
      )
      ERR_UNAUTHORIZED
    )
    ERR_MILESTONE_NOT_FOUND
  )
)

(define-public (review-milestone (milestone-id uint) (approved bool) (review-comment (string-ascii 512)))
  (let (
    (reviewer tx-sender)
  )
    (if (is-authorized-reviewer reviewer)
      (if (is-none (map-get? milestone-reviews { milestone-id: milestone-id, reviewer: reviewer }))
        (match (map-get? milestones { milestone-id: milestone-id })
          milestone
          (if (is-eq (get status milestone) "under-review")
            (begin
              (map-set milestone-reviews
                { milestone-id: milestone-id, reviewer: reviewer }
                {
                  approved: approved,
                  review-comment: review-comment,
                  reviewed-at: stacks-block-height
                }
              )
              (update-milestone-counts milestone-id approved)
              (check-milestone-completion milestone-id)
              (ok true)
            )
            ERR_INVALID_MILESTONE_STATUS
          )
          ERR_MILESTONE_NOT_FOUND
        )
        ERR_ALREADY_REVIEWED
      )
      ERR_UNAUTHORIZED
    )
  )
)

(define-public (authorize-reviewer (reviewer principal) (expertise-area (string-ascii 128)))
  (if (is-eq tx-sender CONTRACT_OWNER)
    (begin
      (map-set authorized-reviewers
        { reviewer: reviewer }
        { authorized: true, expertise-area: expertise-area }
      )
      (ok true)
    )
    ERR_UNAUTHORIZED
  )
)

(define-public (register-publication (milestone-id uint) (publication-title (string-ascii 256)) (journal-name (string-ascii 128)) (doi (string-ascii 128)))
  (match (map-get? milestones { milestone-id: milestone-id })
    milestone
    (if (is-eq (get researcher milestone) tx-sender)
      (if (is-eq (get status milestone) "completed")
        (begin
          (map-set milestone-publications
            { milestone-id: milestone-id }
            {
              publication-title: publication-title,
              journal-name: journal-name,
              doi: doi,
              publication-date: stacks-block-height
            }
          )
          (ok true)
        )
        ERR_INVALID_MILESTONE_STATUS
      )
      ERR_UNAUTHORIZED
    )
    ERR_MILESTONE_NOT_FOUND
  )
)

(define-public (update-min-reviewers (new-min uint))
  (if (is-eq tx-sender CONTRACT_OWNER)
    (if (and (>= new-min u1) (<= new-min u10))
      (begin
        (var-set min-reviewers new-min)
        (ok true)
      )
      ERR_INVALID_PARAMETERS
    )
    ERR_UNAUTHORIZED
  )
)

;; Read-only Functions
(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones { milestone-id: milestone-id })
)

(define-read-only (get-researcher-milestones (researcher principal))
  (map-get? researcher-milestones { researcher: researcher })
)

(define-read-only (get-milestone-review (milestone-id uint) (reviewer principal))
  (map-get? milestone-reviews { milestone-id: milestone-id, reviewer: reviewer })
)

(define-read-only (get-milestone-publication (milestone-id uint))
  (map-get? milestone-publications { milestone-id: milestone-id })
)

(define-read-only (is-reviewer-authorized (reviewer principal))
  (is-authorized-reviewer reviewer)
)

(define-read-only (get-milestone-count)
  (var-get milestone-counter)
)

(define-read-only (get-min-reviewers)
  (var-get min-reviewers)
)
