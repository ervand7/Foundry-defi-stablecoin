.DEFAULT_GOAL := help
.PHONY: help install build test test-fork coverage gas fmt lint slither anvil deploy-anvil deploy-sepolia

ANVIL_RPC := http://127.0.0.1:8545
# First account of anvil's default mnemonic. It is unlocked on the node, so no key is needed here.
ANVIL_SENDER := 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
# Name of an encrypted keystore created with `cast wallet import`.
ACCOUNT ?= deployer

help: ## List the available targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "} {printf "  %-16s %s\n", $$1, $$2}'

install: ## Fetch the pinned dependencies
	git submodule update --init

build: ## Compile and print contract sizes
	forge build --sizes

test: ## Unit, fuzz and invariant tests (fork tests run only if MAINNET_RPC_URL is set)
	forge test

test-fork: ## Fork tests against mainnet, needs MAINNET_RPC_URL pointing at an archive node
	forge test --match-path 'test/fork/*' -vv

coverage: ## Coverage of src/
	forge coverage --no-match-coverage '(test|script)/'

gas: ## Gas report from the unit tests
	forge test --match-path 'test/unit/*' --gas-report

fmt: ## Format
	forge fmt

lint: ## Formatting check and forge lint
	forge fmt --check
	forge lint

slither: ## Static analysis, config in slither.config.json
	slither .

anvil: ## Start a local node
	anvil

deploy-anvil: ## Deploy to the local node, with mock tokens and feeds
	forge script script/DeployDSC.s.sol --rpc-url $(ANVIL_RPC) --unlocked --sender $(ANVIL_SENDER) --broadcast

deploy-sepolia: ## Deploy to Sepolia and verify, signing with the $(ACCOUNT) keystore
	forge script script/DeployDSC.s.sol --rpc-url sepolia --account $(ACCOUNT) --broadcast --verify
