import time, json
from web3 import Web3
from eth_account import Account

RPC = 'https://ethereum-sepolia-rpc.publicnode.com'
w3 = Web3(Web3.HTTPProvider(RPC))

KEY_B = '0xfb61354d7e3f60ccb39e65a2e96d91f7120001a1d0e911fc5e40bb2269875b95'
acct = Account.from_key(KEY_B)

USDC = '0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C'
WETH = '0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83'
ROUTER = '0x5B74ecfB35730aC8b0a51629590D0C21DE0D2594'
CUSTODY = '0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd'

print(f'Setting up Wallet B: {acct.address}')
print(f'ETH Balance: {w3.eth.get_balance(acct.address)/1e18:.4f} ETH')

erc20_abi = [
    {'name': 'mint', 'type': 'function', 'inputs': [{'name': 'to', 'type': 'address'}, {'name': 'amount', 'type': 'uint256'}], 'outputs': []},
    {'name': 'approve', 'type': 'function', 'inputs': [{'name': 'spender', 'type': 'address'}, {'name': 'amount', 'type': 'uint256'}], 'outputs': [{'name': '', 'type': 'bool'}]},
    {'name': 'balanceOf', 'type': 'function', 'inputs': [{'name': 'account', 'type': 'address'}], 'outputs': [{'name': '', 'type': 'uint256'}]},
    {'name': 'allowance', 'type': 'function', 'inputs': [{'name': 'owner', 'type': 'address'}, {'name': 'spender', 'type': 'address'}], 'outputs': [{'name': '', 'type': 'uint256'}]}
]

usdc_c = w3.eth.contract(address=USDC, abi=erc20_abi)
weth_c = w3.eth.contract(address=WETH, abi=erc20_abi)

def send_tx(tx_dict, gas_limit=200000):
    for attempt in range(5):
        try:
            curr_nonce = w3.eth.get_transaction_count(acct.address, 'pending')
            base_fee = w3.eth.get_block('latest')['baseFeePerGas']
            tx = dict(tx_dict)
            tx.update({
                'from': acct.address,
                'nonce': curr_nonce,
                'gas': gas_limit,
                'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(2, 'gwei')),
                'maxPriorityFeePerGas': w3.to_wei(1.5, 'gwei'),
                'chainId': 11155111
            })
            signed = acct.sign_transaction(tx)
            tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
            receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
            if receipt.status != 1:
                raise Exception(f'Tx reverted: {tx_hash.hex()}')
            return receipt, tx_hash
        except Exception as e:
            print(f'Attempt {attempt+1} failed: {e}. Retrying...')
            time.sleep(3)
    raise Exception('Failed after 5 attempts')

# 1. Mint 10,000 USDC and 500 WETH if needed
u_bal = usdc_c.functions.balanceOf(acct.address).call()
if u_bal < 1000 * 1e6:
    print('Minting 10,000 USDC...')
    tx = usdc_c.functions.mint(acct.address, int(10000 * 1e6)).build_transaction()
    send_tx(tx, 150000)
    print('USDC minted!')

w_bal = weth_c.functions.balanceOf(acct.address).call()
if w_bal < 10 * 1e18:
    print('Minting 500 WETH...')
    tx = weth_c.functions.mint(acct.address, int(500 * 1e18)).build_transaction()
    send_tx(tx, 150000)
    print('WETH minted!')

# 2. Approve Router and Custody
max_uint = 2**256 - 1
for spender, name in [(ROUTER, 'Router'), (CUSTODY, 'Custody')]:
    if usdc_c.functions.allowance(acct.address, spender).call() < 1000000 * 1e6:
        print(f'Approving USDC to {name}...')
        tx = usdc_c.functions.approve(spender, max_uint).build_transaction()
        send_tx(tx, 250000)
    if weth_c.functions.allowance(acct.address, spender).call() < 1000 * 1e18:
        print(f'Approving WETH to {name}...')
        tx = weth_c.functions.approve(spender, max_uint).build_transaction()
        send_tx(tx, 250000)

print(f'Wallet B USDC: {usdc_c.functions.balanceOf(acct.address).call()/1e6:.2f}')
print(f'Wallet B WETH: {weth_c.functions.balanceOf(acct.address).call()/1e18:.2f}')
print('Wallet B funding and approvals ready!')
