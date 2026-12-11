// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/**
 * @title MultiSigWallet
 * @author Blockchain Assignment
 * @notice A multi-signature wallet that holds ETH and releases funds only after a
 *         configurable number of owners approve a submitted transaction.
 * @dev Security model:
 *      - Every state-changing entry point is restricted to registered owners.
 *      - Execution follows the Checks-Effects-Interactions pattern: the transaction is
 *        marked as executed before the external call, and a non-reentrancy lock guards
 *        the function.
 *      - A failed external call reverts the whole execution, so approvals, the executed
 *        flag and the ETH balance of the wallet stay unchanged and the transaction can be
 *        retried later.
 */
contract MultiSigWallet {
    /*//////////////////////////////////////////////////////////////
                                STRUCTS
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice A transaction submitted by an owner.
     * @param to            Recipient of the call.
     * @param value         Amount of wei to send.
     * @param data          Calldata forwarded to the recipient.
     * @param executed      True once the transaction executed successfully.
     * @param approvalCount Number of owners that currently approve the transaction.
     */
    struct Transaction {
        address to;
        uint256 value;
        bytes data;
        bool executed;
        uint256 approvalCount;
    }

    /*//////////////////////////////////////////////////////////////
                                ERRORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Thrown when an address argument is the zero address.
    error ZeroAddress();

    /// @notice Thrown when the owner list is empty.
    error NotEnoughOwners();

    /// @notice Thrown when the same owner appears twice in the owner list.
    /// @param owner The duplicated owner address.
    error DuplicateOwner(address owner);

    /// @notice Thrown when the approval threshold is zero or larger than the owner count.
    /// @param threshold         Requested threshold.
    /// @param ownerCount        Number of valid owners.
    error InvalidThreshold(uint256 threshold, uint256 ownerCount);

    /// @notice Thrown when the caller is not a registered owner.
    /// @param caller The rejected caller.
    error NotOwner(address caller);

    /// @notice Thrown when the recipient of a transaction is the zero address.
    error InvalidRecipient();

    /// @notice Thrown when a transaction id does not exist.
    /// @param txId The requested transaction id.
    error TransactionDoesNotExist(uint256 txId);

    /// @notice Thrown when a transaction was already executed.
    /// @param txId The already executed transaction id.
    error TransactionAlreadyExecuted(uint256 txId);

    /// @notice Thrown when an owner approves the same transaction twice.
    /// @param txId  The transaction id.
    /// @param owner The owner that already approved.
    error AlreadyApproved(uint256 txId, address owner);

    /// @notice Thrown when an owner tries to revoke an approval that does not exist.
    /// @param txId  The transaction id.
    /// @param owner The owner that did not approve.
    error NotApproved(uint256 txId, address owner);

    /// @notice Thrown when execution is requested before the threshold is reached.
    /// @param txId       The transaction id.
    /// @param approvals  Current number of approvals.
    /// @param required   Required number of approvals.
    error InsufficientApprovals(uint256 txId, uint256 approvals, uint256 required);

    /// @notice Thrown when the external call of an executed transaction fails.
    /// @param to         The recipient of the failed call.
    /// @param value      The value of the failed call.
    /// @param returnData The revert data returned by the recipient.
    error TransactionFailed(address to, uint256 value, bytes returnData);

    /// @notice Thrown when a reentrant call is detected.
    error ReentrancyDetected();

    /*//////////////////////////////////////////////////////////////
                                EVENTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Emitted when ETH enters the wallet.
    /// @param sender  The address that sent the ETH.
    /// @param amount  The amount of wei received.
    /// @param balance The new wallet balance.
    event Deposit(address indexed sender, uint256 amount, uint256 balance);

    /// @notice Emitted when an owner submits a transaction.
    /// @param txId  The new transaction id.
    /// @param owner The submitting owner.
    /// @param to    The recipient.
    /// @param value The amount of wei to send.
    /// @param data  The calldata forwarded to the recipient.
    event TransactionSubmitted(
        uint256 indexed txId, address indexed owner, address indexed to, uint256 value, bytes data
    );

    /// @notice Emitted when an owner approves a transaction.
    /// @param txId          The transaction id.
    /// @param owner         The approving owner.
    /// @param approvalCount The approval count after the approval.
    event TransactionApproved(uint256 indexed txId, address indexed owner, uint256 approvalCount);

    /// @notice Emitted when an owner revokes an approval.
    /// @param txId          The transaction id.
    /// @param owner         The revoking owner.
    /// @param approvalCount The approval count after the revocation.
    event TransactionRevoked(uint256 indexed txId, address indexed owner, uint256 approvalCount);

    /// @notice Emitted when an approved transaction executes successfully.
    /// @param txId  The transaction id.
    /// @param owner The owner that executed the transaction.
    /// @param to    The recipient.
    /// @param value The amount of wei sent.
    event TransactionExecuted(
        uint256 indexed txId, address indexed owner, address indexed to, uint256 value
    );

    /*//////////////////////////////////////////////////////////////
                                CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @dev Value of `_status` while no execution is in progress.
    uint256 private constant _NOT_ENTERED = 1;

    /// @dev Value of `_status` while an execution is in progress.
    uint256 private constant _ENTERED = 2;

    /*//////////////////////////////////////////////////////////////
                                STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @notice Required number of approvals before a transaction can execute.
    uint256 public requiredApprovals;

    /// @notice Number of transactions submitted so far.
    uint256 public transactionCount;

    /// @dev Registered owner of the wallet.
    mapping(address account => bool) private _owners;

    /// @dev List of registered owners.
    address[] private _ownerList;

    /// @dev Transaction id to transaction data.
    mapping(uint256 txId => Transaction) private _transactions;

    /// @dev Transaction id to owner to approval flag.
    mapping(uint256 txId => mapping(address owner => bool)) private _approvals;

    /// @dev Reentrancy lock.
    uint256 private _status;

    /*//////////////////////////////////////////////////////////////
                                MODIFIERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Reverts when the caller is not a registered owner.
    modifier onlyOwner() {
        if (!_owners[msg.sender]) revert NotOwner(msg.sender);
        _;
    }

    /// @dev Reverts on a reentrant call.
    modifier nonReentrant() {
        if (_status == _ENTERED) revert ReentrancyDetected();
        _status = _ENTERED;
        _;
        _status = _NOT_ENTERED;
    }

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Deploys the wallet with an owner set and an approval threshold.
     * @dev Reverts when the owner list is empty, when an owner is the zero address,
     *      when an owner is duplicated, or when the threshold is out of range.
     * @param ownerList     The initial owners. Must be unique and non-zero.
     * @param threshold     Number of approvals needed to execute a transaction.
     */
    constructor(address[] memory ownerList, uint256 threshold) {
        uint256 ownerCount = ownerList.length;
        if (ownerCount == 0) revert NotEnoughOwners();
        if (threshold == 0 || threshold > ownerCount) {
            revert InvalidThreshold(threshold, ownerCount);
        }

        for (uint256 i; i < ownerCount; ++i) {
            address owner = ownerList[i];
            // The loop only reads calldata and is bounded by the owner count.
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (owner == address(0)) revert ZeroAddress();
            // forge-lint: disable-next-line(require-revert-in-loop)
            if (_owners[owner]) revert DuplicateOwner(owner);
            _owners[owner] = true;
            _ownerList.push(owner);
        }

        requiredApprovals = threshold;
        _status = _NOT_ENTERED;
    }

    /*//////////////////////////////////////////////////////////////
                            ETH RECEPTION
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Accepts plain ETH deposits and emits a Deposit event.
     * @dev ETH sent with calldata is rejected on purpose: only plain transfers are
     *      accepted, so accidental calls with data do not silently fund the wallet.
     */
    receive() external payable {
        emit Deposit(msg.sender, msg.value, address(this).balance);
    }

    /*//////////////////////////////////////////////////////////////
                          TRANSACTION LIFECYCLE
    //////////////////////////////////////////////////////////////*/

    /**
     * @notice Submits a new transaction for owner approval.
     * @dev Only owners can submit. The transaction starts with zero approvals and is
     *      not executed. Submitting does not guarantee funds are available.
     * @param to    The recipient. Must not be the zero address.
     * @param value The amount of wei to send.
     * @param data  The calldata forwarded to the recipient.
     * @return txId The identifier of the new transaction.
     */
    function submitTransaction(address to, uint256 value, bytes calldata data)
        external
        onlyOwner
        returns (uint256 txId)
    {
        if (to == address(0)) revert InvalidRecipient();

        txId = transactionCount;
        _transactions[txId] =
            Transaction({ to: to, value: value, data: data, executed: false, approvalCount: 0 });
        unchecked {
            ++transactionCount;
        }

        emit TransactionSubmitted(txId, msg.sender, to, value, data);
    }

    /**
     * @notice Approves a pending transaction.
     * @dev An owner can approve only once. Executed transactions cannot be approved.
     * @param txId The transaction id.
     */
    function approveTransaction(uint256 txId) external onlyOwner {
        Transaction storage txn = _getTransaction(txId);
        if (txn.executed) revert TransactionAlreadyExecuted(txId);
        if (_approvals[txId][msg.sender]) revert AlreadyApproved(txId, msg.sender);

        _approvals[txId][msg.sender] = true;
        unchecked {
            ++txn.approvalCount;
        }

        emit TransactionApproved(txId, msg.sender, txn.approvalCount);
    }

    /**
     * @notice Revokes the caller's approval of a pending transaction.
     * @dev An owner can revoke only an approval that exists. Executed transactions
     *      cannot be changed.
     * @param txId The transaction id.
     */
    function revokeApproval(uint256 txId) external onlyOwner {
        Transaction storage txn = _getTransaction(txId);
        if (txn.executed) revert TransactionAlreadyExecuted(txId);
        if (!_approvals[txId][msg.sender]) revert NotApproved(txId, msg.sender);

        _approvals[txId][msg.sender] = false;
        unchecked {
            --txn.approvalCount;
        }

        emit TransactionRevoked(txId, msg.sender, txn.approvalCount);
    }

    /**
     * @notice Executes a transaction that reached the approval threshold.
     * @dev Order of operations: validate, mark executed, then call the recipient.
     *      A failed external call reverts the entire execution, so the transaction
     *      stays unexecuted and keeps its approvals.
     * @param txId The transaction id.
     */
    function executeTransaction(uint256 txId) external nonReentrant onlyOwner {
        Transaction storage txn = _getTransaction(txId);
        if (txn.executed) revert TransactionAlreadyExecuted(txId);

        uint256 approvals = txn.approvalCount;
        if (approvals < requiredApprovals) {
            revert InsufficientApprovals(txId, approvals, requiredApprovals);
        }

        // Effects before interactions: the transaction is marked as executed and the event is
        // emitted before the external call. A failed call reverts both, so no false state or
        // false log can survive.
        txn.executed = true;

        address to = txn.to;
        uint256 value = txn.value;
        bytes memory data = txn.data;

        emit TransactionExecuted(txId, msg.sender, to, value);

        // The nonReentrant lock is already active and the transaction is already executed, so
        // this transfer cannot be reentered. Sending to an owner-chosen address is the purpose
        // of the wallet.
        // forge-lint: disable-next-line(arbitrary-send-eth, reentrancy-eth)
        (bool success, bytes memory returnData) = to.call{ value: value }(data);
        if (!success) revert TransactionFailed(to, value, returnData);
    }

    /*//////////////////////////////////////////////////////////////
                            VIEW FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice Returns all wallet owners.
    /// @return owners The owner list.
    function getOwners() external view returns (address[] memory owners) {
        owners = _ownerList;
    }

    /// @notice Returns true when the account is an owner.
    /// @param account The account to check.
    /// @return True when the account is an owner.
    function isOwner(address account) external view returns (bool) {
        return _owners[account];
    }

    /// @notice Returns the number of transactions submitted so far.
    /// @return The transaction count.
    function getTransactionCount() external view returns (uint256) {
        return transactionCount;
    }

    /**
     * @notice Returns the stored data of a transaction.
     * @param txId The transaction id.
     * @return txn The transaction data.
     */
    function getTransaction(uint256 txId) external view returns (Transaction memory txn) {
        txn = _getTransaction(txId);
    }

    /// @notice Returns the current approval count of a transaction.
    /// @param txId The transaction id.
    /// @return The approval count.
    function getApprovalCount(uint256 txId) external view returns (uint256) {
        return _getTransaction(txId).approvalCount;
    }

    /// @notice Returns true when the owner approved the transaction.
    /// @param txId  The transaction id.
    /// @param owner The owner to check.
    /// @return True when the approval exists.
    function hasApproved(uint256 txId, address owner) external view returns (bool) {
        if (txId >= transactionCount) revert TransactionDoesNotExist(txId);
        return _approvals[txId][owner];
    }

    /// @notice Returns the approval threshold.
    /// @return The required number of approvals.
    function getRequiredApprovals() external view returns (uint256) {
        return requiredApprovals;
    }

    /*//////////////////////////////////////////////////////////////
                          INTERNAL FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /**
     * @dev Loads a transaction and reverts when the id does not exist.
     * @param txId The transaction id.
     * @return txn The stored transaction.
     */
    function _getTransaction(uint256 txId) internal view returns (Transaction storage txn) {
        if (txId >= transactionCount) revert TransactionDoesNotExist(txId);
        txn = _transactions[txId];
    }
}
