// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ILOVE20Token} from "./interfaces/ILOVE20Token.sol";
import {IUniswapV2Pair} from "./interfaces/UniswapV2/IUniswapV2Pair.sol";
import {IUniswapV2Router02} from "./interfaces/UniswapV2/IUniswapV2Router02.sol";
import {IStakeErrors} from "./interfaces/IStake.sol";

/// @dev Pair redemption, exact token receipts and fee conversion for Stake. Stake owns the LP ledger.
library StakeLiquidity {
    using SafeERC20 for IERC20;

    function checkReceived(address token, address recipient, uint256 balanceBefore, uint256 expected) internal view {
        uint256 received = IERC20(token).balanceOf(recipient) - balanceBefore;
        if (received != expected) revert IStakeErrors.InexactTokenTransfer(token, expected, received);
    }

    function burnLp(IUniswapV2Pair pairContract, address tokenAddress, address to)
        internal
        returns (uint256 tokenAmount, uint256 parentTokenAmount)
    {
        address parentTokenAddress = ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS();
        uint256 tokenBalanceBefore = IERC20(tokenAddress).balanceOf(to);
        uint256 parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(to);
        // forge-lint: disable-next-line(reentrancy-no-eth)
        (uint256 amount0, uint256 amount1) = pairContract.burn(to);
        if (tokenAddress == pairContract.token0()) {
            (tokenAmount, parentTokenAmount) = (amount0, amount1);
        } else {
            (tokenAmount, parentTokenAmount) = (amount1, amount0);
        }
        checkReceived(tokenAddress, to, tokenBalanceBefore, tokenAmount);
        checkReceived(parentTokenAddress, to, parentBalanceBefore, parentTokenAmount);
    }

    function swapAndBurn(
        address tokenAddress,
        address pair,
        uint256 tokenBurned,
        uint256 parentTokenBurned,
        address router
    ) internal returns (uint256 totalTokenBurned) {
        totalTokenBurned = tokenBurned;
        if (parentTokenBurned > 0) {
            totalTokenBurned += _swapParentTokenForToken(tokenAddress, pair, parentTokenBurned, router);
        }
        if (totalTokenBurned > 0) {
            // forge-lint: disable-next-line(reentrancy-no-eth)
            ILOVE20Token(tokenAddress).burn(totalTokenBurned);
        }
    }

    function _swapParentTokenForToken(address tokenAddress, address pair, uint256 parentTokenAmount, address router)
        private
        returns (uint256 tokenAmountOut)
    {
        address parentTokenAddress = ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS();
        address[] memory path = new address[](2);
        path[0] = parentTokenAddress;
        path[1] = tokenAddress;

        uint256[] memory amounts = IUniswapV2Router02(router).getAmountsOut(parentTokenAmount, path);
        uint256 amountOutMin = amounts[amounts.length - 1];

        // forge-lint: disable-next-line(reentrancy-no-eth)
        IERC20(parentTokenAddress).forceApprove(router, parentTokenAmount);
        uint256 parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(pair);
        uint256 tokenBalanceBefore = IERC20(tokenAddress).balanceOf(address(this));
        // forge-lint: disable-next-item(reentrancy-no-eth)
        amounts = IUniswapV2Router02(router).swapExactTokensForTokens(
            parentTokenAmount, amountOutMin, path, address(this), block.timestamp
        );
        tokenAmountOut = amounts[amounts.length - 1];
        checkReceived(parentTokenAddress, pair, parentBalanceBefore, parentTokenAmount);
        checkReceived(tokenAddress, address(this), tokenBalanceBefore, tokenAmountOut);
    }
}
