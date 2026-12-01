import time, json
from web3 import Web3
from eth_account import Account

RPC = 'https://ethereum-sepolia-rpc.publicnode.com'
w3 = Web3(Web3.HTTPProvider(RPC))

KEY_B = '0xfb61354d7e3f60ccb39e65a2e96d91f7120001a1d0e911fc5e40bb2269875b95'
acct = Account.from_key(KEY_B)

CUSTODY = '0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd'
USDC = '0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C'
WETH = '0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83'
HOOK = '0xEF6DC7A942D87681aE68C81EDA297b79B720aAC4'

with open('/home/sparkout/Hook/contracts/out/LootPositionCustody.sol/LootPositionCustody.json') as f:
    custody_abi = json.load(f)['abi']
with open('/home/sparkout/Hook/contracts/out/MockERC20.sol/MockERC20.json') as f:
    erc20_abi = json.load(f)['abi']

custody = w3.eth.contract(address=CUSTODY, abi=custody_abi)
usdc_token = w3.eth.contract(address=USDC, abi=erc20_abi)
weth_token = w3.eth.contract(address=WETH, abi=erc20_abi)

nonce = w3.eth.get_transaction_count(acct.address, 'pending')

def send_tx(tx_dict, gas_limit=1500000):
    global nonce
    base_fee = w3.eth.get_block('latest')['baseFeePerGas']
    tx_dict.update({
        'from': acct.address,
        'nonce': nonce,
        'gas': gas_limit,
        'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(2, 'gwei')),
        'maxPriorityFeePerGas': w3.to_wei(1.5, 'gwei'),
        'chainId': 11155111
    })
    signed = acct.sign_transaction(tx_dict)
    tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
    nonce += 1
    receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
    if receipt.status != 1:
        raise Exception(f'Tx failed: {tx_hash.hex()}')
    return receipt, tx_hash

print('Checking token approvals...')
allow_usdc = usdc_token.functions.allowance(acct.address, CUSTODY).call()
if allow_usdc < 2000 * 1e6:
    print('Approving USDC...')
    tx = usdc_token.functions.approve(CUSTODY, int(1000000 * 1e6)).build_transaction({'gas': 100000})
    send_tx(tx, gas_limit=100000)

allow_weth = weth_token.functions.allowance(acct.address, CUSTODY).call()
if allow_weth < 100 * 1e18:
    print('Approving WETH...')
    tx = weth_token.functions.approve(CUSTODY, int(1000 * 1e18)).build_transaction({'gas': 100000})
    send_tx(tx, gas_limit=100000)

key = (WETH, USDC, 8388608, 60, HOOK)
tickLower = -265440
tickUpper = -265080
liquidity = 10_000_000_000_000_000 # 1e16
maxWeth = int(100 * 1e18)
maxUsdc = int(2000 * 1e6)
deadline = int(time.time()) + 1800

print(f'2. Opening position in range [{tickLower}, {tickUpper}]...')
open_tx = custody.functions.openPosition(
    key, tickLower, tickUpper, liquidity, maxWeth, maxUsdc, deadline
).build_transaction({'from': acct.address, 'gas': 4500000})
receipt, tx_hash = send_tx(open_tx, gas_limit=4500000)
print(f'Position opened! Tx: {tx_hash.hex()}')

pool_id = bytes.fromhex('24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0')
bonus = custody.functions.bonusOf(pool_id, acct.address).call()
print(f'Wallet B LP Bonus Points: {bonus}')
print(f'Custody accountingDisabled: {custody.functions.accountingDisabled().call()}')
