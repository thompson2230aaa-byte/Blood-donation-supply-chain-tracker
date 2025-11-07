;; Blood Custody Ledger
;; Tracks blood products from donation to transfusion with full chain-of-custody

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-UNIT-NOT-FOUND (err u101))
(define-constant ERR-UNIT-ALREADY-EXISTS (err u102))
(define-constant ERR-INVALID-BLOOD-TYPE (err u103))
(define-constant ERR-INVALID-STATUS (err u104))
(define-constant ERR-EXPIRED (err u105))
(define-constant ERR-TEMPERATURE-OUT-OF-RANGE (err u106))
(define-constant ERR-INCOMPATIBLE-BLOOD-TYPE (err u107))
(define-constant ERR-ALREADY-TRANSFUSED (err u108))
(define-constant ERR-INVALID-TEMPERATURE (err u109))

;; Blood type constants (encoded as uint)
(define-constant BLOOD-TYPE-A-POS u1)
(define-constant BLOOD-TYPE-A-NEG u2)
(define-constant BLOOD-TYPE-B-POS u3)
(define-constant BLOOD-TYPE-B-NEG u4)
(define-constant BLOOD-TYPE-AB-POS u5)
(define-constant BLOOD-TYPE-AB-NEG u6)
(define-constant BLOOD-TYPE-O-POS u7)
(define-constant BLOOD-TYPE-O-NEG u8)

;; Status constants
(define-constant STATUS-COLLECTED u1)
(define-constant STATUS-STORED u2)
(define-constant STATUS-IN-TRANSIT u3)
(define-constant STATUS-TESTED u4)
(define-constant STATUS-AVAILABLE u5)
(define-constant STATUS-TRANSFUSED u6)
(define-constant STATUS-EXPIRED u7)

;; Temperature thresholds (in Celsius * 10 for precision)
(define-constant MIN-TEMP u10)  ;; 1C
(define-constant MAX-TEMP u60)  ;; 6C

;; Data Variables
(define-data-var unit-id-nonce uint u0)

;; Data Maps
(define-map blood-units
    { unit-id: uint }
    {
        donor-id: (string-ascii 64),
        blood-type: uint,
        collection-date: uint,
        expiration-date: uint,
        status: uint,
        current-facility: principal,
        current-temperature: uint,
        last-temp-check: uint,
        tested: bool,
        transfused: bool
    }
)

(define-map custody-chain
    { unit-id: uint, sequence: uint }
    {
        timestamp: uint,
        from-facility: principal,
        to-facility: principal,
        action: (string-ascii 128),
        temperature: uint,
        notes: (string-ascii 256)
    }
)

(define-map custody-sequence
    { unit-id: uint }
    { current-sequence: uint }
)

(define-map donor-records
    { donor-id: (string-ascii 64) }
    {
        blood-type: uint,
        last-donation: uint,
        total-donations: uint,
        screened: bool,
        eligible: bool
    }
)

(define-map testing-results
    { unit-id: uint }
    {
        blood-type-confirmed: uint,
        test-date: uint,
        tested-by: principal,
        cross-match-compatible: bool,
        notes: (string-ascii 256)
    }
)

(define-map facility-inventory
    { facility: principal, blood-type: uint }
    { count: uint }
)

;; Private helper functions
(define-private (is-valid-blood-type (blood-type uint))
    (and (>= blood-type u1) (<= blood-type u8))
)

(define-private (is-authorized-facility (facility principal))
    (or (is-eq facility tx-sender) (is-eq tx-sender CONTRACT-OWNER))
)

(define-private (is-temperature-valid (temp uint))
    (and (>= temp MIN-TEMP) (<= temp MAX-TEMP))
)

(define-private (get-custody-seq (unit-id uint))
    (default-to { current-sequence: u0 } (map-get? custody-sequence { unit-id: unit-id }))
)

;; Read-only functions
(define-read-only (get-blood-unit (unit-id uint))
    (map-get? blood-units { unit-id: unit-id })
)

(define-read-only (get-custody-record (unit-id uint) (sequence uint))
    (map-get? custody-chain { unit-id: unit-id, sequence: sequence })
)

(define-read-only (get-donor-record (donor-id (string-ascii 64)))
    (map-get? donor-records { donor-id: donor-id })
)

(define-read-only (get-testing-result (unit-id uint))
    (map-get? testing-results { unit-id: unit-id })
)

(define-read-only (get-facility-inventory (facility principal) (blood-type uint))
    (default-to { count: u0 } (map-get? facility-inventory { facility: facility, blood-type: blood-type }))
)

(define-read-only (get-custody-sequence-count (unit-id uint))
    (get current-sequence (get-custody-seq unit-id))
)

;; Public functions

;; Register a donor
(define-public (register-donor (donor-id (string-ascii 64)) (blood-type uint) (screened bool) (eligible bool))
    (begin
        (asserts! (is-valid-blood-type blood-type) ERR-INVALID-BLOOD-TYPE)
        
        (map-set donor-records
            { donor-id: donor-id }
            {
                blood-type: blood-type,
                last-donation: u0,
                total-donations: u0,
                screened: screened,
                eligible: eligible
            }
        )
        
        (ok true)
    )
)

;; Record a blood donation
(define-public (record-donation (donor-id (string-ascii 64)) (blood-type uint) (collection-facility principal) (expiration-blocks uint))
    (let
        (
            (new-unit-id (+ (var-get unit-id-nonce) u1))
            (donor (map-get? donor-records { donor-id: donor-id }))
            (expiration-date (+ stacks-block-height expiration-blocks))
        )
        (asserts! (is-valid-blood-type blood-type) ERR-INVALID-BLOOD-TYPE)
        (asserts! (is-some donor) ERR-NOT-AUTHORIZED)
        
        ;; Create blood unit record
        (map-set blood-units
            { unit-id: new-unit-id }
            {
                donor-id: donor-id,
                blood-type: blood-type,
                collection-date: stacks-block-height,
                expiration-date: expiration-date,
                status: STATUS-COLLECTED,
                current-facility: collection-facility,
                current-temperature: u40,
                last-temp-check: stacks-block-height,
                tested: false,
                transfused: false
            }
        )
        
        ;; Initialize custody chain
        (map-set custody-sequence
            { unit-id: new-unit-id }
            { current-sequence: u1 }
        )
        
        (map-set custody-chain
            { unit-id: new-unit-id, sequence: u1 }
            {
                timestamp: stacks-block-height,
                from-facility: collection-facility,
                to-facility: collection-facility,
                action: "COLLECTION",
                temperature: u40,
                notes: "Blood unit collected from donor"
            }
        )
        
        ;; Update donor record
        (match donor
            donor-info
                (map-set donor-records
                    { donor-id: donor-id }
                    (merge donor-info 
                        { 
                            last-donation: stacks-block-height,
                            total-donations: (+ (get total-donations donor-info) u1)
                        }
                    )
                )
            false
        )
        
        ;; Update facility inventory
        (let ((current-inventory (get count (get-facility-inventory collection-facility blood-type))))
            (map-set facility-inventory
                { facility: collection-facility, blood-type: blood-type }
                { count: (+ current-inventory u1) }
            )
        )
        
        (var-set unit-id-nonce new-unit-id)
        (ok new-unit-id)
    )
)

;; Record storage
(define-public (record-storage (unit-id uint) (storage-facility principal) (temperature uint))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
            (seq (get current-sequence (get-custody-seq unit-id)))
        )
        (asserts! (is-temperature-valid temperature) ERR-TEMPERATURE-OUT-OF-RANGE)
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        
        ;; Update blood unit
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit 
                {
                    status: STATUS-STORED,
                    current-facility: storage-facility,
                    current-temperature: temperature,
                    last-temp-check: stacks-block-height
                }
            )
        )
        
        ;; Add custody record
        (map-set custody-chain
            { unit-id: unit-id, sequence: (+ seq u1) }
            {
                timestamp: stacks-block-height,
                from-facility: (get current-facility unit),
                to-facility: storage-facility,
                action: "STORAGE",
                temperature: temperature,
                notes: "Unit moved to storage"
            }
        )
        
        (map-set custody-sequence
            { unit-id: unit-id }
            { current-sequence: (+ seq u1) }
        )
        
        (ok true)
    )
)

;; Record transport
(define-public (record-transport (unit-id uint) (from-facility principal) (to-facility principal) (temperature uint))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
            (seq (get current-sequence (get-custody-seq unit-id)))
        )
        (asserts! (is-temperature-valid temperature) ERR-TEMPERATURE-OUT-OF-RANGE)
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        
        ;; Update blood unit
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit 
                {
                    status: STATUS-IN-TRANSIT,
                    current-facility: to-facility,
                    current-temperature: temperature,
                    last-temp-check: stacks-block-height
                }
            )
        )
        
        ;; Add custody record
        (map-set custody-chain
            { unit-id: unit-id, sequence: (+ seq u1) }
            {
                timestamp: stacks-block-height,
                from-facility: from-facility,
                to-facility: to-facility,
                action: "TRANSPORT",
                temperature: temperature,
                notes: "Unit transported between facilities"
            }
        )
        
        (map-set custody-sequence
            { unit-id: unit-id }
            { current-sequence: (+ seq u1) }
        )
        
        ;; Update inventory counts
        (let 
            (
                (from-inventory (get count (get-facility-inventory from-facility (get blood-type unit))))
                (to-inventory (get count (get-facility-inventory to-facility (get blood-type unit))))
            )
            (map-set facility-inventory
                { facility: from-facility, blood-type: (get blood-type unit) }
                { count: (if (> from-inventory u0) (- from-inventory u1) u0) }
            )
            (map-set facility-inventory
                { facility: to-facility, blood-type: (get blood-type unit) }
                { count: (+ to-inventory u1) }
            )
        )
        
        (ok true)
    )
)

;; Record blood testing
(define-public (record-testing (unit-id uint) (confirmed-blood-type uint) (compatible bool) (notes (string-ascii 256)))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
        )
        (asserts! (is-valid-blood-type confirmed-blood-type) ERR-INVALID-BLOOD-TYPE)
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        
        ;; Update blood unit
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit { status: STATUS-TESTED, tested: true })
        )
        
        ;; Record testing results
        (map-set testing-results
            { unit-id: unit-id }
            {
                blood-type-confirmed: confirmed-blood-type,
                test-date: stacks-block-height,
                tested-by: tx-sender,
                cross-match-compatible: compatible,
                notes: notes
            }
        )
        
        (ok true)
    )
)

;; Mark unit as available
(define-public (mark-available (unit-id uint))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
        )
        (asserts! (get tested unit) ERR-INVALID-STATUS)
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        (asserts! (< stacks-block-height (get expiration-date unit)) ERR-EXPIRED)
        
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit { status: STATUS-AVAILABLE })
        )
        
        (ok true)
    )
)

;; Record transfusion
(define-public (record-transfusion (unit-id uint) (recipient-facility principal) (notes (string-ascii 256)))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
            (seq (get current-sequence (get-custody-seq unit-id)))
        )
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        (asserts! (< stacks-block-height (get expiration-date unit)) ERR-EXPIRED)
        (asserts! (is-eq (get status unit) STATUS-AVAILABLE) ERR-INVALID-STATUS)
        
        ;; Update blood unit
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit 
                {
                    status: STATUS-TRANSFUSED,
                    transfused: true,
                    current-facility: recipient-facility
                }
            )
        )
        
        ;; Add custody record
        (map-set custody-chain
            { unit-id: unit-id, sequence: (+ seq u1) }
            {
                timestamp: stacks-block-height,
                from-facility: (get current-facility unit),
                to-facility: recipient-facility,
                action: "TRANSFUSION",
                temperature: (get current-temperature unit),
                notes: notes
            }
        )
        
        (map-set custody-sequence
            { unit-id: unit-id }
            { current-sequence: (+ seq u1) }
        )
        
        ;; Update inventory
        (let ((current-inventory (get count (get-facility-inventory (get current-facility unit) (get blood-type unit)))))
            (map-set facility-inventory
                { facility: (get current-facility unit), blood-type: (get blood-type unit) }
                { count: (if (> current-inventory u0) (- current-inventory u1) u0) }
            )
        )
        
        (ok true)
    )
)

;; Update temperature reading
(define-public (update-temperature (unit-id uint) (new-temperature uint))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
        )
        (asserts! (is-temperature-valid new-temperature) ERR-TEMPERATURE-OUT-OF-RANGE)
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit 
                {
                    current-temperature: new-temperature,
                    last-temp-check: stacks-block-height
                }
            )
        )
        
        (ok true)
    )
)

;; Mark unit as expired
(define-public (mark-expired (unit-id uint))
    (let
        (
            (unit (unwrap! (map-get? blood-units { unit-id: unit-id }) ERR-UNIT-NOT-FOUND))
        )
        (asserts! (not (get transfused unit)) ERR-ALREADY-TRANSFUSED)
        (asserts! (>= stacks-block-height (get expiration-date unit)) ERR-INVALID-STATUS)
        
        (map-set blood-units
            { unit-id: unit-id }
            (merge unit { status: STATUS-EXPIRED })
        )
        
        ;; Update inventory
        (let ((current-inventory (get count (get-facility-inventory (get current-facility unit) (get blood-type unit)))))
            (map-set facility-inventory
                { facility: (get current-facility unit), blood-type: (get blood-type unit) }
                { count: (if (> current-inventory u0) (- current-inventory u1) u0) }
            )
        )
        
        (ok true)
    )
)

