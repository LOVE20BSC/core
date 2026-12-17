// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ILaunch, DistributorMode, LaunchInitParams} from "./interfaces/ILaunch.sol";
import {ILaunchDistributor} from "./interfaces/distributor/ILaunchDistributor.sol";
import {ILOVE20Token} from "./interfaces/ILOVE20Token.sol";
import {IMemberNFT} from "./interfaces/IMemberNFT.sol";
import {IUniswapV2Factory} from "./interfaces/UniswapV2/IUniswapV2Factory.sol";
import {LOVE20Token} from "./LOVE20Token.sol";
import {Pagination} from "@libs/Pagination.sol";

contract Launch is ILaunch {
    using Pagination for address[];

    address public MINT_ADDRESS;
    address public MEMBER_NFT_ADDRESS;
    address public ROOT_PARENT_TOKEN_ADDRESS;
    address public FIRST_TOKEN_ADDRESS;
    address public PAIR_FACTORY_ADDRESS;

    uint256 public TOKEN_SYMBOL_LENGTH;
    uint256 public LAUNCH_COUNT_THRESHOLD_RATIO;
    uint256 public MAX_LAUNCH_COUNT;
    uint256 public LAUNCH_AMOUNT;
    uint256 public MAX_SUPPLY;
    uint256 public constant MAX_TOKEN_SYMBOL_LENGTH = 32;
    uint256 public constant MAX_TOKEN_NAME_LENGTH = 96;
    uint256 public constant TEST_PREFIX_BYTES = 4;

    modifier onlyMint() {
        if (msg.sender != MINT_ADDRESS) revert NotMintContract(msg.sender);
        _;
    }

    modifier onlyMemberOwner(uint256 memberId) {
        if (_ownerOf(memberId) != msg.sender) revert NotMemberOwner(memberId);
        _;
    }

    address[] internal _tokens;
    // tokenAddress => parent token address; the zero address means Launch did not create the token
    mapping(address => address) internal _parentTokenByTokenAddress;
    // symbol => token address; symbols are unique and the first token is registered too
    mapping(string => address) internal _tokenAddressBySymbol;
    // parentTokenAddress => creation-ordered children
    mapping(address => address[]) internal _childTokens;
    // distributor => creation-ordered tokens whose first supply was minted to the distributor
    mapping(address => address[]) internal _tokensByDistributor;
    // tokenAddress => distributor whose first supply was minted to the distributor
    mapping(address => address) internal _distributorByTokenAddress;

    // tokenAddress => memberId => available integer launch count
    mapping(address => mapping(uint256 => uint256)) internal _remainingLaunchCount;
    // tokenAddress => issued launch count; consumption and merging do not decrease it
    mapping(address => uint256) internal _issuedLaunchCount;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(LaunchInitParams memory params) {
        MINT_ADDRESS = params.mintAddress;
        MEMBER_NFT_ADDRESS = params.memberNFTAddress;
        ROOT_PARENT_TOKEN_ADDRESS = params.rootParentTokenAddress;
        PAIR_FACTORY_ADDRESS = params.pairFactoryAddress;
        LAUNCH_COUNT_THRESHOLD_RATIO = params.launchCountThresholdRatio;
        MAX_LAUNCH_COUNT = params.maxLaunchCount;
        TOKEN_SYMBOL_LENGTH = params.tokenSymbolLength;
        LAUNCH_AMOUNT = params.launchAmount;
        MAX_SUPPLY = params.maxSupply;

        address firstToken = _createToken(params.rootParentTokenAddress, params.name, params.symbol, params.distributor);
        FIRST_TOKEN_ADDRESS = firstToken;
        _registerToken(firstToken, params.rootParentTokenAddress, params.symbol, params.distributor);

        _ensurePair(firstToken, params.rootParentTokenAddress);

        // forge-lint: disable-next-item(reentrancy-events)
        emit GenesisTokenCreated({
            tokenAddress: firstToken,
            parentTokenAddress: params.rootParentTokenAddress,
            distributor: params.distributor,
            name: params.name,
            symbol: params.symbol
        });
    }

    function isLOVE20Token(address tokenAddress) public view returns (bool) {
        return _parentTokenByTokenAddress[tokenAddress] != address(0);
    }

    function launchToken(
        string calldata tokenSymbol,
        address parentTokenAddress,
        uint256 memberId,
        address distributor,
        DistributorMode distributorMode,
        bytes calldata distributorData
    ) external onlyMemberOwner(memberId) returns (address tokenAddress) {
        _checkValidTokenSymbol(tokenSymbol);
        if (distributor == address(0)) revert ZeroDistributorAddress();
        _checkDistributorMode(distributorMode, distributor);

        if (!isLOVE20Token(parentTokenAddress)) {
            revert ParentTokenNotRegistered(parentTokenAddress);
        }

        uint256 availableCount = _remainingLaunchCount[parentTokenAddress][memberId];
        if (availableCount == 0) revert InsufficientLaunchCount(memberId, 1, availableCount);

        {
            uint256 remainingCount = availableCount - 1;
            _remainingLaunchCount[parentTokenAddress][memberId] = remainingCount;

            emit LaunchCountConsumed({
                tokenAddress: parentTokenAddress,
                memberId: memberId,
                remaining: remainingCount
            });
        }

        string memory parentTokenSymbol = ILOVE20Token(parentTokenAddress).symbol();
        string memory subTokenSymbol = _addTestPrefixIfNeeded(tokenSymbol, parentTokenSymbol);
        if (_tokenAddressBySymbol[subTokenSymbol] != address(0)) {
            revert TokenSymbolAlreadyExists(keccak256(bytes(subTokenSymbol)));
        }
        string memory tokenName = string.concat(subTokenSymbol, "@", parentTokenSymbol);

        tokenAddress = _createToken(parentTokenAddress, tokenName, subTokenSymbol, distributor);
        _registerToken(tokenAddress, parentTokenAddress, subTokenSymbol, distributor);

        _ensurePair(tokenAddress, parentTokenAddress);

        // forge-lint: disable-next-item(reentrancy-events)
        emit TokenLaunched({
            tokenAddress: tokenAddress,
            parentTokenAddress: parentTokenAddress,
            launcherMemberId: memberId,
            distributor: distributor,
            distributorMode: distributorMode,
            name: tokenName,
            symbol: subTokenSymbol
        });

        if (distributorMode == DistributorMode.Callback) {
            ILaunchDistributor(distributor).onTokenLaunched(tokenAddress, parentTokenAddress, memberId, distributorData);
        }
    }

    function mergeLaunchCount(address tokenAddress, uint256 sourceMemberId, uint256 targetMemberId, uint256 count)
        external
        onlyMemberOwner(sourceMemberId)
    {
        if (sourceMemberId == targetMemberId) {
            revert SourceEqualsTarget(sourceMemberId);
        }
        if (count == 0) revert ZeroCount();

        if (!isLOVE20Token(tokenAddress)) {
            revert TokenNotRegistered(tokenAddress);
        }

        _ownerOf(targetMemberId);

        uint256 sourceCount = _remainingLaunchCount[tokenAddress][sourceMemberId];
        if (sourceCount < count) revert InsufficientLaunchCount(sourceMemberId, count, sourceCount);

        uint256 sourceRemaining = sourceCount - count;
        uint256 targetRemaining = _remainingLaunchCount[tokenAddress][targetMemberId] + count;
        _remainingLaunchCount[tokenAddress][sourceMemberId] = sourceRemaining;
        _remainingLaunchCount[tokenAddress][targetMemberId] = targetRemaining;

        emit LaunchCountMerged({
            tokenAddress: tokenAddress,
            sourceMemberId: sourceMemberId,
            targetMemberId: targetMemberId,
            count: count,
            sourceRemaining: sourceRemaining,
            targetRemaining: targetRemaining
        });
    }

    function addLaunchCount(address tokenAddress, uint256 memberId, uint256 count)
        external
        onlyMint
    {
        if (count == 0) revert ZeroCount();
        if (!isLOVE20Token(tokenAddress)) revert TokenNotRegistered(tokenAddress);

        uint256 issuedCount = _issuedLaunchCount[tokenAddress];
        if (count > MAX_LAUNCH_COUNT - issuedCount) {
            revert LaunchCountLimitExceeded(tokenAddress, count, MAX_LAUNCH_COUNT - issuedCount);
        }

        _addLaunchCount(tokenAddress, memberId, count);
    }

    function remainingLaunchCount(address tokenAddress, uint256 memberId) external view returns (uint256) {
        return _remainingLaunchCount[tokenAddress][memberId];
    }

    function issuedLaunchCount(address tokenAddress) external view returns (uint256) {
        return _issuedLaunchCount[tokenAddress];
    }

    function tokens(uint256 offset, uint256 limit, bool reverse)
        external
        view
        returns (address[] memory tokenList, uint256 totalCount)
    {
        return _tokens.paginate(offset, limit, reverse);
    }

    function childTokens(address parentTokenAddress, uint256 offset, uint256 limit, bool reverse)
        external
        view
        returns (address[] memory tokenList, uint256 totalCount)
    {
        return _childTokens[parentTokenAddress].paginate(offset, limit, reverse);
    }

    function tokensByDistributor(address distributor, uint256 offset, uint256 limit, bool reverse)
        external
        view
        returns (address[] memory tokenList, uint256 totalCount)
    {
        return _tokensByDistributor[distributor].paginate(offset, limit, reverse);
    }

    function tokenAddressBySymbol(string calldata symbol) external view returns (address) {
        return _tokenAddressBySymbol[symbol];
    }

    function parentToken(address tokenAddress) external view returns (address) {
        return _parentTokenByTokenAddress[tokenAddress];
    }

    function distributorByTokenAddress(address tokenAddress) external view returns (address) {
        return _distributorByTokenAddress[tokenAddress];
    }

    function _createToken(address parentTokenAddress, string memory name, string memory symbol, address distributor)
        internal
        returns (address tokenAddress)
    {
        uint256 nameLength = bytes(name).length;
        if (nameLength == 0) revert TokenNameEmpty();
        if (nameLength > MAX_TOKEN_NAME_LENGTH) revert TokenNameTooLong(nameLength, MAX_TOKEN_NAME_LENGTH);

        uint256 symbolLength = bytes(symbol).length;
        if (symbolLength == 0) revert TokenSymbolEmpty();
        if (symbolLength > MAX_TOKEN_SYMBOL_LENGTH) revert TokenSymbolTooLong(symbolLength, MAX_TOKEN_SYMBOL_LENGTH);

        tokenAddress = address(
            new LOVE20Token(name, symbol, LAUNCH_AMOUNT, MAX_SUPPLY, distributor, MINT_ADDRESS, parentTokenAddress)
        );
    }

    function _registerToken(
        address tokenAddress,
        address parentTokenAddress,
        string memory symbol,
        address distributor
    ) private {
        _tokens.push(tokenAddress);
        _parentTokenByTokenAddress[tokenAddress] = parentTokenAddress;
        _tokenAddressBySymbol[symbol] = tokenAddress;
        _childTokens[parentTokenAddress].push(tokenAddress);
        _tokensByDistributor[distributor].push(tokenAddress);
        _distributorByTokenAddress[tokenAddress] = distributor;
    }

    /// @dev Load-bearing: called only after every launch ledger is written, so a factory that calls
    ///      back into Launch finds the symbol, token, count and distributor ledgers already consistent.
    function _ensurePair(address tokenAddress, address parentTokenAddress) private {
        IUniswapV2Factory factory = IUniswapV2Factory(PAIR_FACTORY_ADDRESS);
        if (factory.getPair(tokenAddress, parentTokenAddress) == address(0)) {
            address pair = factory.createPair(tokenAddress, parentTokenAddress);
            if (pair == address(0)) revert PairCreationFailed(parentTokenAddress);
        }
    }

    function _ownerOf(uint256 memberId) internal view returns (address) {
        return IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);
    }

    function _checkValidTokenSymbol(string calldata tokenSymbol) internal view {
        bytes calldata symbolBytes = bytes(tokenSymbol);
        uint256 length = symbolBytes.length;

        if (length != TOKEN_SYMBOL_LENGTH) revert InvalidTokenSymbolLength(length, TOKEN_SYMBOL_LENGTH);
        if (!_isValidTokenSymbolBytes(symbolBytes)) revert InvalidTokenSymbolCharacters();
    }

    function _isValidTokenSymbolBytes(bytes calldata symbolBytes) internal pure returns (bool) {
        uint256 length = symbolBytes.length;
        uint256 i = 0;
        while (i < length) {
            uint8 byteValue = uint8(symbolBytes[i]);
            if (byteValue >= 0x41 && byteValue <= 0x5A) {
                i += 1;
            } else if (i > 0 && byteValue >= 0x30 && byteValue <= 0x39) {
                i += 1;
            } else if (_isChineseChar(symbolBytes, i, length)) {
                i += 3;
            } else {
                return false;
            }
        }
        return true;
    }

    function _isChineseChar(bytes calldata symbolBytes, uint256 start, uint256 length)
        internal
        pure
        returns (bool)
    {
        if (start + 3 > length) return false;

        uint8 byte2 = uint8(symbolBytes[start + 1]);
        uint8 byte3 = uint8(symbolBytes[start + 2]);
        if (byte2 < 0x80 || byte2 > 0xBF || byte3 < 0x80 || byte3 > 0xBF) return false;

        uint8 byte1 = uint8(symbolBytes[start]);
        if (byte1 == 0xE4) return byte2 >= 0xB8;
        return byte1 >= 0xE5 && byte1 <= 0xE9;
    }

    function _checkDistributorMode(
        DistributorMode distributorMode,
        address distributor
    ) internal view {
        if (distributorMode == DistributorMode.NoCallback) {
            return;
        }
        if (distributor.code.length == 0) revert DistributorNotContract(distributor);
    }

    function _addTestPrefixIfNeeded(string calldata tokenSymbol, string memory prefixSourceSymbol)
        internal
        pure
        returns (string memory)
    {
        bytes memory symbolBytes = bytes(prefixSourceSymbol);
        if (
            symbolBytes.length >= TEST_PREFIX_BYTES && symbolBytes[0] == "T" && symbolBytes[1] == "e"
                && symbolBytes[2] == "s" && symbolBytes[3] == "t"
        ) {
            return string(abi.encodePacked("Test", tokenSymbol));
        }
        return tokenSymbol;
    }

    function _addLaunchCount(
        address tokenAddress,
        uint256 memberId,
        uint256 count
    ) private {
        uint256 issuedCount = _issuedLaunchCount[tokenAddress] + count;
        _issuedLaunchCount[tokenAddress] = issuedCount;
        _remainingLaunchCount[tokenAddress][memberId] += count;
        emit LaunchCountAdded({
            tokenAddress: tokenAddress,
            memberId: memberId,
            count: count,
            issuedCount: issuedCount,
            memberRemaining: _remainingLaunchCount[tokenAddress][memberId]
        });
    }
}
