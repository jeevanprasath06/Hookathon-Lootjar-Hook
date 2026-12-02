// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title SimpleMultisig
/// @notice Minimal OpenZeppelin-style N-of-M owner used for protocol administration.
/// @dev Self-contained because this repository does not vendor OpenZeppelin, and OpenZeppelin v5
///      does not ship a multisig implementation. The contract keeps the familiar owner/threshold
///      model and supports batch execution so an owner can authorize, initialize, and seed a pool
///      atomically in one transaction. Owner changes require a threshold-approved self-call and
///      invalidate all pending transactions from the previous configuration.
/// @custom:security-invariant Every state-changing call requires `threshold` confirmations from
///         distinct owners. A batch is proposed as a self-call and uses the same confirmation
///         path, so it cannot bypass the threshold.
contract SimpleMultisig {
    error NotOwner();
    error OnlySelf();
    error InvalidOwners();
    error InvalidThreshold();
    error DuplicateOwner();
    error TransactionMissing();
    error AlreadyConfirmed();
    error AlreadyExecuted();
    error NotEnoughConfirmations();
    error LengthMismatch();
    error StaleTransaction();
    error CallFailed(bytes returnData);

    event OwnerSet(address indexed owner, bool enabled);
    event ThresholdSet(uint256 threshold);
    event TransactionSubmitted(
        uint256 indexed txId, address indexed proposer, address indexed to, uint256 value, bytes data
    );
    event TransactionConfirmed(uint256 indexed txId, address indexed owner);
    event TransactionExecuted(uint256 indexed txId, address indexed executor);
    event BatchExecuted(address indexed executor, uint256 calls);

    struct Transaction {
        address to;
        uint256 value;
        bytes data;
        uint256 confirmations;
        bool executed;
    }

    address[] public owners;
    mapping(address => bool) public isOwner;
    uint256 public threshold;
    uint256 public nonce;
    uint256 public configurationVersion;
    mapping(uint256 => uint256) public transactionVersion;
    mapping(uint256 => Transaction) public transactions;
    mapping(uint256 => mapping(address => bool)) public confirmed;

    /// @dev Restricts access to configured multisig owners.
    modifier onlyOwner() {
        if (!isOwner[msg.sender]) revert NotOwner();
        _;
    }

    /// @dev Restricts access to self-calls executed through a threshold-approved multisig transaction.
    modifier onlySelf() {
        if (msg.sender != address(this)) revert OnlySelf();
        _;
    }

    /// @notice Configures the initial distinct owners and confirmation threshold.
    /// @param initialOwners Nonzero addresses authorized to confirm transactions.
    /// @param initialThreshold Number of confirmations required to execute.
    constructor(address[] memory initialOwners, uint256 initialThreshold) {
        /*
         * Enforce a non-empty, duplicate-free owner set and a valid nonzero quorum bounded by the
         * owner count so governance cannot lock itself at deployment.
         */
        if (initialOwners.length == 0) revert InvalidOwners();
        if (initialThreshold == 0 || initialThreshold > initialOwners.length) revert InvalidThreshold();

        for (uint256 i = 0; i < initialOwners.length; ++i) {
            address account = initialOwners[i];
            if (account == address(0) || isOwner[account]) revert InvalidOwners();
            isOwner[account] = true;
            owners.push(account);
            emit OwnerSet(account, true);
        }
        threshold = initialThreshold;
        emit ThresholdSet(initialThreshold);
    }

    /// @notice Accepts plain ETH transfers into the multisig wallet.
    receive() external payable { }

    /// @notice Number of configured owners.
    function ownerCount() external view returns (uint256) {
        return owners.length;
    }

    /// @notice Adds an owner through a threshold-approved multisig self-call.
    /// @dev Any owner set change invalidates pending transactions and their confirmations.
    function addOwner(address account) external onlySelf {
        /*
         * A self-call requires the existing threshold and increments configuration version.
         * Pending approvals made under the old owner set become stale.
         */
        if (account == address(0) || isOwner[account]) revert InvalidOwners();
        isOwner[account] = true;
        owners.push(account);
        ++configurationVersion;
        emit OwnerSet(account, true);
    }

    /// @notice Removes an owner while preserving a valid threshold.
    function removeOwner(address account) external onlySelf {
        /*
         * Reject a removal that would leave fewer owners than the threshold. Compact the owner
         * array and invalidate old proposals after membership changes.
         */
        if (!isOwner[account]) revert InvalidOwners();
        if (owners.length - 1 < threshold) revert InvalidThreshold();
        isOwner[account] = false;
        for (uint256 i; i < owners.length; ++i) {
            if (owners[i] == account) {
                owners[i] = owners[owners.length - 1];
                owners.pop();
                break;
            }
        }
        ++configurationVersion;
        emit OwnerSet(account, false);
    }

    /// @notice Replaces an owner atomically without changing the threshold.
    function replaceOwner(address oldOwner, address newOwner) external onlySelf {
        /*
         * Change membership atomically without altering the threshold. Incrementing the version
         * prevents approvals by the old owner set from authorizing later execution.
         */
        if (!isOwner[oldOwner] || newOwner == address(0) || isOwner[newOwner]) revert InvalidOwners();
        isOwner[oldOwner] = false;
        isOwner[newOwner] = true;
        for (uint256 i; i < owners.length; ++i) {
            if (owners[i] == oldOwner) {
                owners[i] = newOwner;
                break;
            }
        }
        ++configurationVersion;
        emit OwnerSet(oldOwner, false);
        emit OwnerSet(newOwner, true);
    }

    /// @notice Changes the approval threshold through a threshold-approved self-call.
    function changeThreshold(uint256 newThreshold) external onlySelf {
        /*
         * A threshold change takes effect through an approved self-call and invalidates pending
         * approvals made under the previous policy.
         */
        if (newThreshold == 0 || newThreshold > owners.length) revert InvalidThreshold();
        threshold = newThreshold;
        ++configurationVersion;
        emit ThresholdSet(newThreshold);
    }

    /// @notice Proposes a single call. The proposer's confirmation is recorded automatically.
    function submit(address to, uint256 value, bytes calldata data) external onlyOwner returns (uint256 txId) {
        /*
         * Record the proposal under the current `configurationVersion` and auto-confirm it for
         * the submitting owner so `1-of-N` or `k-of-N` workflows avoid a duplicate confirm call.
         */
        txId = _submit(to, value, data);
    }

    /// @notice Proposes a batch of calls. Execution is still gated by the confirmation threshold.
    function submitBatch(address[] calldata targets, uint256[] calldata values, bytes[] calldata datas)
        external
        onlyOwner
        returns (uint256 txId)
    {
        /*
         * Validate parallel array lengths up front and wrap the batch as a self-call to
         * `executeBatch`, forcing multi-step pool setup batches through the same threshold gate.
         */
        _checkBatch(targets, values, datas);
        bytes memory data = abi.encodeWithSelector(this.executeBatch.selector, targets, values, datas);
        txId = _submit(address(this), 0, data);
    }

    /// @notice Adds a confirmation to a pending transaction.
    function confirm(uint256 txId) external onlyOwner {
        /*
         * Confirmations count only for the current owner-set version. A duplicate signature or
         * stale proposal cannot add weight toward execution.
         */
        Transaction storage t = transactions[txId];
        if (t.to == address(0)) revert TransactionMissing();
        if (t.executed) revert AlreadyExecuted();
        if (transactionVersion[txId] != configurationVersion) revert StaleTransaction();
        if (confirmed[txId][msg.sender]) revert AlreadyConfirmed();

        confirmed[txId][msg.sender] = true;
        t.confirmations += 1;
        emit TransactionConfirmed(txId, msg.sender);
    }

    /// @notice Executes a transaction once it has reached the confirmation threshold.
    function execute(uint256 txId) external onlyOwner returns (bytes memory result) {
        /*
         * Mark the proposal executed before the external call. Any downstream failure reverts that
         * mark, while a successful call cannot be replayed.
         */
        Transaction storage t = transactions[txId];
        if (t.to == address(0)) revert TransactionMissing();
        if (t.executed) revert AlreadyExecuted();
        if (transactionVersion[txId] != configurationVersion) revert StaleTransaction();
        if (t.confirmations < threshold) revert NotEnoughConfirmations();

        t.executed = true;
        (bool ok, bytes memory returnData) = t.to.call{ value: t.value }(t.data);
        if (!ok) revert CallFailed(returnData);

        emit TransactionExecuted(txId, msg.sender);
        return returnData;
    }

    /// @notice Batch target. Only callable by the multisig itself, through `execute`.
    function executeBatch(address[] calldata targets, uint256[] calldata values, bytes[] calldata datas)
        external
        onlySelf
    {
        /*
         * Execute each owner-approved target in order through the multisig self-call. A failure
         * reverts the entire batch, preserving atomic pool authorization and seeding.
         */
        _checkBatch(targets, values, datas);
        for (uint256 i = 0; i < targets.length; ++i) {
            (bool ok, bytes memory returnData) = targets[i].call{ value: values[i] }(datas[i]);
            if (!ok) revert CallFailed(returnData);
        }
        emit BatchExecuted(address(this), targets.length);
    }

    /// @dev Records a new proposal stamped with the current `configurationVersion` and auto-confirms it for `msg.sender`.
    function _submit(address to, uint256 value, bytes memory data) private returns (uint256 txId) {
        /*
         * Bind the new transaction to `configurationVersion` and mark the proposer confirmed so
         * any subsequent owner-set or threshold rotation automatically invalidates stale drafts.
         */
        txId = nonce++;
        transactionVersion[txId] = configurationVersion;
        transactions[txId] = Transaction({ to: to, value: value, data: data, confirmations: 1, executed: false });
        confirmed[txId][msg.sender] = true;
        emit TransactionSubmitted(txId, msg.sender, to, value, data);
        emit TransactionConfirmed(txId, msg.sender);
    }

    /// @dev Validates that batch target, value, and calldata arrays are non-empty and equal in length.
    function _checkBatch(address[] calldata targets, uint256[] calldata values, bytes[] calldata datas) private pure {
        /*
         * Reject empty or misaligned batch arrays so an owner cannot submit an unexecutable or
         * partially truncated multisig payload.
         */
        if (targets.length != values.length || targets.length != datas.length) revert LengthMismatch();
        if (targets.length == 0) revert LengthMismatch();
    }
}
