// SPDX-License-Identifier: UNLICENSED
// Copyright (c) 2026 Everlong Labs Limited
pragma solidity ^0.8.0;

import 'forge-std/Test.sol';

import '../../helpers/ApprovalTokens.sol';
import 'src/adapters/efficient-prop/EfficientPropAdapter.sol';

/// @notice A front that fills one for one: `swapSender` pulls the whole input from its caller,
///         `swapExactInPaid` takes the input already paid to the pool it names, and each pays the
///         output from its own balance.
contract MockPropAMMFront {
  using TokenHelper for address;

  address public pool;

  function setPool(address p) external {
    pool = p;
  }

  function payPoolOf(uint24) external view returns (address) {
    return pool;
  }

  function swapSender(
    address tokenIn,
    address tokenOut,
    uint256 amountIn,
    uint256,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256) {
    tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
    tokenOut.safeTransfer(recipient, amountIn);
    return amountIn;
  }

  function swapExactInPaid(
    address,
    address tokenOut,
    uint256 amountIn,
    uint256,
    address recipient,
    uint256,
    uint24
  ) external returns (uint256) {
    tokenOut.safeTransfer(recipient, amountIn);
    return amountIn;
  }
}

/// @notice The adapter's approvals, against a mock front and one token of each kind an approval
///         meets: a credit-mode fill (`payPoolOf` zero) approves the front for exactly the input,
///         which the front pulls whole, so no allowance outlives the call, for a standard token, a
///         token that refuses a nonzero-to-nonzero approval and returns nothing (USDT), one that
///         returns nothing, and one with a 96-bit allowance (UNI, COMP).
contract EfficientPropAdapterApprovalTest is Test {
  uint24 constant LISTING = 7;
  uint256 constant AMOUNT = 1_000e6;

  EfficientPropAdapter adapter;
  MockPropAMMFront front;
  StandardToken out;
  address recipient = makeAddr('recipient');

  function setUp() public {
    adapter = new EfficientPropAdapter();
    front = new MockPropAMMFront();
    out = new StandardToken();
    out.mint(address(front), type(uint128).max);
  }

  /// @dev A credit-mode fill of a standard token leaves no allowance to the front.
  function test_creditFill_standardToken_leavesNoAllowance() public {
    _creditFill(ApprovalTokenBase(address(new StandardToken())), AMOUNT);
  }

  /// @dev USDT's approve: two credit fills in a row both pass, each from a zero allowance.
  function test_creditFill_zeroFirstToken_twoFillsInARow() public {
    ApprovalTokenBase token = ApprovalTokenBase(address(new ZeroFirstToken()));
    _creditFill(token, AMOUNT);
    _creditFill(token, AMOUNT / 3);
  }

  /// @dev USDT's approve over an allowance some earlier call left standing: `forceApprove` sets it
  ///      to zero first, and the fill passes and leaves none.
  function test_creditFill_zeroFirstToken_overAStandingAllowance() public {
    ZeroFirstToken token = new ZeroFirstToken();
    vm.prank(address(adapter));
    token.approve(address(front), 5);
    _creditFill(ApprovalTokenBase(address(token)), AMOUNT);
  }

  /// @dev A token whose entries return nothing.
  function test_creditFill_noReturnToken_leavesNoAllowance() public {
    _creditFill(ApprovalTokenBase(address(new NoReturnToken())), AMOUNT);
  }

  /// @dev A 96-bit allowance: the exact approval of the largest input it holds passes.
  function test_creditFill_uint96Token_largestInput() public {
    _creditFill(ApprovalTokenBase(address(new Uint96Token())), type(uint96).max - 1);
  }

  /// @dev A fill the front names a pool for pays the pool and approves nothing.
  function test_paidFill_approvesNothing() public {
    address pool = makeAddr('pool');
    front.setPool(pool);
    StandardToken token = new StandardToken();
    token.mint(address(adapter), AMOUNT);

    (uint256 amountUnused, uint256 amountOut) = adapter.executeEfficientProp(
      abi.encode(address(front), uint256(LISTING)), AMOUNT, address(token), address(out), recipient
    );

    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(amountOut, AMOUNT, 'the front pays one for one');
    assertEq(token.balanceOf(pool), AMOUNT, 'the input paid to the pool the front names');
    assertEq(token.allowance(address(adapter), address(front)), 0, 'no approval on the paid entry');
  }

  /// @dev Fund the adapter with `amountIn`, fill it through the allowance entry, and check that
  ///      the front pulled the whole input and no allowance to it remains.
  function _creditFill(ApprovalTokenBase token, uint256 amountIn) internal {
    token.mint(address(adapter), amountIn);
    uint256 recipientBefore = out.balanceOf(recipient);

    bytes memory data = abi.encode(address(front), uint256(LISTING));
    (uint256 amountUnused, uint256 amountOut) =
      adapter.executeEfficientProp(data, amountIn, address(token), address(out), recipient);

    assertEq(amountUnused, 0, 'a fill takes the whole input');
    assertEq(amountOut, amountIn, 'the front pays one for one');
    assertEq(out.balanceOf(recipient) - recipientBefore, amountIn, 'paid to recipient');
    assertEq(token.balanceOf(address(adapter)), 0, 'the front pulled the whole input');
    assertEq(token.allowance(address(adapter), address(front)), 0, 'no allowance stands');
  }
}
