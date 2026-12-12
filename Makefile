SEPOLIA_RPC_URL ?= https://ethereum-sepolia-rpc.publicnode.com
export SEPOLIA_RPC_URL

.PHONY: build test fork fixtures fmt verify-deployment

build:
	forge build --sizes

test:          ## unit and invariant tests (fork tests skip themselves without an RPC)
	SEPOLIA_RPC_URL= forge test

fork:          ## the treasury against Aave v3's real Sepolia contracts
	forge test --match-path 'test/fork/*'

fixtures:      ## rebuild test letters with Souspli's own format library (needs ../souspli installed)
	./souspli/gen-fixtures.sh

fmt:
	forge fmt

verify-deployment:  ## check roles and wiring of the live deployment
	forge script script/Verify.s.sol --rpc-url sepolia
