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
custody = w3.eth.contract(address=CUSTODY, abi=custody_abi)

key = (WETH, USDC, 8388608, 60, HOOK)
depositLiquidity = 35_000_000_000_000_000 # 3.5e16
maxWeth = int(50 * 1e18) # 50 WETH
maxUsdc = int(2000 * 1e6) # 2000 USDC
deadline = int(time.time()) + 1800

print(f'Depositing in-range liquidity for Wallet B: {acct.address}')
print(f'Range: [-265440, -265260] (Current tick ~ -265320)')

base_fee = w3.eth.get_block('latest')['baseFeePerGas']
nonce = w3.eth.get_transaction_count(acct.address, 'pending')

tx = custody.functions.openPosition(
    key,
    -265440,
    -265260,
    depositLiquidity,
    maxWeth,
    maxUsdc,
    deadline
).build_transaction({
    'from': acct.address,
    'nonce': nonce,
    'gas': 2500000,
    'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(2, 'gwei')),
    'maxPriorityFeePerGas': w3.to_wei(1.5, 'gwei'),
    'chainId': 11155111
})

signed = acct.sign_transaction(tx)
tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
print(f'Deposit tx sent: {tx_hash.hex()}')

receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
print(f'Deposit mined in block {receipt.blockNumber} with status {receipt.status}!')

# Check bonus of Wallet B
with open('/home/sparkout/Hook/contracts/out/LootJarHook.sol/LootJarHook.json') as f:
    hook_abi = json.load(f)['abi']
hook = w3.eth.contract(address=HOOK, abi=hook_abi)

pid = '0x24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0'
bonus = custody.functions.bonusOf(pid, acct.address).call()
print(f'Wallet B LP Bonus Points: {bonus}')
