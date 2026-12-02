moved {
  from = module.bastion
  to   = module.bastion[0]
}

moved {
  from = module.postgres
  to   = module.postgres[0]
}

moved {
  from = azurerm_key_vault_secret.runtime_postgres
  to   = azurerm_key_vault_secret.runtime_postgres[0]
}

# Installs still on Azure Cache for Redis keep the cache and its `redis` Key Vault
# secret (now treated as customer-provided) instead of having them destroyed.
removed {
  from = module.redis

  lifecycle {
    destroy = false
  }
}

removed {
  from = azurerm_key_vault_secret.runtime_redis

  lifecycle {
    destroy = false
  }
}

moved {
  from = azurerm_key_vault_secret.runtime_redis_managed
  to   = azurerm_key_vault_secret.runtime_redis_managed[0]
}
