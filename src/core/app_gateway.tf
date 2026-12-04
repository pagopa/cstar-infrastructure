locals {

  # List of trusted client certificate names for RTP circuit breaker mTLS
  # To add new certificate write the secret name below.
  rtp_cb_trusted_client_certificate_names = [
    "cstar-${var.env_short}-rtp-aruba-cb-chain",
    "cstar-${var.env_short}-rtp-actalis-cb-chain",
    "cstar-${var.env_short}-rtp-actalis-eu-qa-cb-chain",
    "cstar-${var.env_short}-rtp-infocert-ca3-cb-chain",
    "cstar-${var.env_short}-rtp-infocert-ca4-cb-chain",
    "cstar-${var.env_short}-rtp-digicert-cb-chain",
    "cstar-${var.env_short}-rtp-thawte-cb-chain",
    "cstar-${var.env_short}-rtp-le-r10-cb-chain",
    "cstar-${var.env_short}-rtp-le-r11-cb-chain",
    "cstar-${var.env_short}-rtp-posteitaliane-cb-chain",
  ]

  # Additional trusted certificates for non-production environments
  # To add new certificate ( not in production environment ) write the secret name below.
  not_prod_trusted_client_certificate_names = [
    "cstar-${var.env_short}-rtp-nexi-cb-chain"
  ]

  # Combined list of all trusted certificates based on environment
  all_trusted_client_certificate_names = flatten([
    local.rtp_cb_trusted_client_certificate_names,
    var.env != "prod" ? local.not_prod_trusted_client_certificate_names : []
  ])

  # Issuer mutual authentication profile certificates from Key Vault
  issuer_mauth_profile_trusted_client_certificates = [
    {
      secret_name  = "cstar-${var.env_short}-issuer-chain"
      key_vault_id = module.key_vault.id
    },
    {
      secret_name  = "cstar-${var.env_short}-issuer-chain-${var.internal_ca_intermediate}"
      key_vault_id = module.key_vault.id
    }
  ]
  main_trusted_client_certificates_full = concat(
    local.issuer_mauth_profile_trusted_client_certificates,
    [for name in local.rtp_cb_trusted_client_certificate_names : {
      secret_name  = name
      key_vault_id = module.key_vault.id
    }]
  )
  not_prod_trusted_client_certificates = [
    for name in local.not_prod_trusted_client_certificate_names : {
      secret_name  = name
      key_vault_id = module.key_vault.id
    }
  ]

  all_trusted_client_certificates = flatten([
    local.main_trusted_client_certificates_full,
    var.env != "prod" ? local.not_prod_trusted_client_certificates : []
  ])
}


# Application Gateway module configuration for multi-AZ deployment
module "app_gw_maz" {
  source = "./.terraform/modules/__v3__/app_gateway"

  resource_group_name = azurerm_resource_group.rg_vnet.name
  location            = azurerm_resource_group.rg_vnet.location
  name                = "${local.project}-app-gw-maz"

  # SKU
  sku_name = var.app_gateway_sku_name
  sku_tier = var.app_gateway_sku_tier

  # Scaling
  app_gateway_min_capacity = var.app_gateway_min_capacity
  app_gateway_max_capacity = var.app_gateway_max_capacity


  # WAF
  waf_enabled = var.app_gateway_waf_enabled
  waf_disabled_rule_group = [
    {
      rule_group_name = "REQUEST-920-PROTOCOL-ENFORCEMENT"
      rules           = ["920300", ]
    }
  ]

  # Networking
  subnet_id    = module.appgateway-snet.id
  public_ip_id = azurerm_public_ip.appgateway_public_ip.id
  zones        = [1, 2, 3]

  # Configure backends
  backends = {
    apim = {
      protocol                    = "Https"
      host                        = trim(azurerm_dns_a_record.dns_a_appgw_api.fqdn, ".")
      port                        = 443
      ip_addresses                = module.apim.private_ip_addresses
      fqdns                       = [azurerm_dns_a_record.dns_a_appgw_api.fqdn]
      probe                       = "/status-0123456789abcdef"
      probe_name                  = "probe-apim"
      request_timeout             = 60
      pick_host_name_from_backend = false
    }

    apim-sse = {
      protocol                    = "Https"
      host                        = trim(azurerm_dns_a_record.dns_a_appgw_api.fqdn, ".")
      port                        = 443
      ip_addresses                = module.apim.private_ip_addresses
      fqdns                       = [azurerm_dns_a_record.dns_a_appgw_api.fqdn]
      probe                       = "/status-0123456789abcdef"
      probe_name                  = "probe-apim-sse"
      request_timeout             = 180
      pick_host_name_from_backend = false
    }

    portal = {
      protocol     = "Https"
      host         = trim(azurerm_dns_a_record.dns_a_apim_dev_portal.fqdn, ".")
      port         = 443
      ip_addresses = module.apim.private_ip_addresses
      fqdns = [
        azurerm_dns_a_record.dns_a_apim_dev_portal.fqdn
      ]
      probe                       = "/signin"
      probe_name                  = "probe-portal"
      request_timeout             = 60
      pick_host_name_from_backend = false
    }

    management = {
      protocol     = "Https"
      host         = trim(azurerm_dns_a_record.dns-a-managementcstar.fqdn, ".")
      port         = 443
      ip_addresses = module.apim.private_ip_addresses
      fqdns = [
        azurerm_dns_a_record.dns-a-managementcstar.fqdn
      ]
      probe                       = "/ServiceStatus"
      probe_name                  = "probe-management"
      request_timeout             = 60
      pick_host_name_from_backend = false
    }
  }

  ssl_profiles = [
    {
      name = "${local.project}-issuer-mauth-profile"
      trusted_client_certificate_names = [
        "${local.project}-issuer-chain",

        # https://pagopa.atlassian.net/wiki/spaces/DEVOPS/pages/1578500101/MTLS+su+application+gateway
        "${local.project}-issuer-chain-${var.internal_ca_intermediate}"
      ]
      verify_client_cert_issuer_dn = true
      ssl_policy = {
        disabled_protocols = []
        policy_type        = "Custom"
        policy_name        = ""
        # with Custom type set empty policy_name (not required by the provider)
        cipher_suites = [
          "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
          "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
          "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA",
          "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA"
        ]
        min_protocol_version = "TLSv1_2"
      }
    },
    {
      name                             = "${local.project}-rtp-cb-mauth-profile"
      trusted_client_certificate_names = local.all_trusted_client_certificate_names
      verify_client_cert_issuer_dn     = false
      ssl_policy = {
        disabled_protocols = []
        policy_type        = "Custom"
        policy_name        = ""
        # with Custom type set empty policy_name (not required by the provider)
        cipher_suites = [
          "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
          "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
          "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA",
          "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA"
        ]
        min_protocol_version = "TLSv1_2"
      }
    }
  ]

  trusted_client_certificates = local.all_trusted_client_certificates

  # Configure listeners
  listeners = {
    app_io = {
      protocol           = "Https"
      host               = local.app_gateway_api_io_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_api_io_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.app_gw_io_cstar[0].secret_id,
          data.azurerm_key_vault_certificate.app_gw_io_cstar[0].version
        )
      }
    }

    issuer_acquirer = {
      protocol           = "Https"
      host               = local.app_gateway_api_hostname
      port               = 443
      ssl_profile_name   = "${local.project}-issuer-mauth-profile"
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_api_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.app_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.app_gw_cstar.version
        )
      }
    }

    portal = {
      protocol           = "Https"
      host               = local.app_gateway_portal_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_portal_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.portal_cstar.secret_id,
          data.azurerm_key_vault_certificate.portal_cstar.version
        )
      }
    }

    management = {
      protocol           = "Https"
      host               = local.app_gateway_management_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_management_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.management_cstar.secret_id,
          data.azurerm_key_vault_certificate.management_cstar.version
        )
      }
    }

    rtp = {
      protocol           = "Https"
      host               = local.app_gateway_api_rtp_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_api_rtp_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.rtp_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.rtp_gw_cstar.version
        )
      }
    }

    rtp-cb = {
      protocol           = "Https"
      host               = local.app_gateway_api_rtp_cb_hostname
      port               = 443
      ssl_profile_name   = "${local.project}-rtp-cb-mauth-profile"
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_api_rtp_cb_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.rtp_cb_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.rtp_cb_gw_cstar.version
        )
      }
    }

    mcshared = {
      protocol           = "Https"
      host               = local.app_gateway_mcshared_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_mcshared_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.mcshared_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.mcshared_gw_cstar.version
        )
      }
    }

    itw = {
      protocol           = "Https"
      host               = local.app_gateway_itw_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_itw_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.itw_cstar.secret_id,
          data.azurerm_key_vault_certificate.itw_cstar.version
        )
      }
    }

    emd = {
      protocol           = "Https"
      host               = local.app_gateway_api_emd_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_api_emd_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.emd_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.emd_gw_cstar.version
        )
      }
    }

    platform = {
      protocol           = "Https"
      host               = local.app_gateway_platform_hostname
      port               = 443
      ssl_profile_name   = null
      firewall_policy_id = null

      certificate = {
        name = local.app_gateway_platform_certificate_name
        id = trimsuffix(
          data.azurerm_key_vault_certificate.platform_gw_cstar.secret_id,
          data.azurerm_key_vault_certificate.platform_gw_cstar.version
        )
      }
    }

  }

  # maps listener to backend
  routes = {

    api = {
      listener              = "app_io"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-api-io"
      priority              = 10
    }

    broker = {
      listener              = "issuer_acquirer"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-broker-api"
      priority              = 30
    }

    portal = {
      listener              = "portal"
      backend               = "portal"
      priority              = 20
      rewrite_rule_set_name = null
    }

    mangement = {
      listener              = "management"
      backend               = "management"
      rewrite_rule_set_name = null
      priority              = 40

    }

    rtp-cb-api = {
      listener              = "rtp-cb"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-api-rtp-cb"
      priority              = 45
    }

    rtp-api = {
      listener              = "rtp"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-api-rtp"
      priority              = 50
    }

    mcshared-api = {
      listener              = "mcshared"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-api-mcshared"
      priority              = 60
    }

    api-emd = {
      listener              = "emd"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-api-emd"
      priority              = 70
    }

    platform = {
      listener              = "platform"
      backend               = "apim"
      rewrite_rule_set_name = "rewrite-rule-set-platform"
      priority              = 80
    }

    itw-api = {
      listener              = "itw"
      listener              = "itw"
      backend               = "apim-sse"
      rewrite_rule_set_name = "rewrite-rule-set-api-itw"
      priority              = 90
    }
  }

  rewrite_rule_sets = [
    {
      name = "rewrite-rule-set-broker-api"
      rewrite_rules = [{
        name          = "mauth-headers"
        rule_sequence = 100
        conditions    = []
        request_header_configurations = [
          {
            header_name  = "X-Client-Certificate-Verification"
            header_value = "{var_client_certificate_verification}"
          },
          {
            header_name  = "X-Client-Certificate-End-Date"
            header_value = "{var_client_certificate_end_date}"
          }
        ]
        response_header_configurations = []
        url                            = null
        },
        {
          name          = "remove-tracing-headers"
          rule_sequence = 10
          conditions    = []
          request_header_configurations = [
            {
              header_name  = "Ocp-Apim-Trace"
              header_value = ""
            }
          ]
          response_header_configurations = [
            {
              header_name  = "Ocp-Apim-Trace-Location"
              header_value = ""
            }
          ]
          url = null
      }]
    },
    {
      name = "rewrite-rule-set-api-rtp"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = "/rtp/.*"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    },
    {
      name = "rewrite-rule-set-api-rtp-cb"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = "/rtp/cb/.*"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        },
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = "/rtp/cb/.*"
              ignore_case = true
              negate      = false
            }
          ]
          request_header_configurations = [
            {
              header_name  = "X-Client-Certificate-Serial"
              header_value = "{var_client_certificate_serial}"
            }
          ]
          response_header_configurations = []
          url                            = null
        }
      ]
    },
    {
      name = "rewrite-rule-set-api-mcshared"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              # First rollout: expose Listmonk through the gateway in DEV only.
              variable    = "var_uri_path"
              pattern     = var.env == "dev" ? "(auth/.*|auth-itn/.*|^/listmonk/.*)" : "(auth/.*|auth-itn/.*)"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        },
        {
          name          = "deny-query-string-client-id"
          rule_sequence = 20
          conditions = [
            {
              variable    = "var_query_string"
              pattern     = "client_id=security-admin-console"
              ignore_case = true
              negate      = false
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    },
    {
      name = "rewrite-rule-set-api-itw"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = "(auth-itn/.*)"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    },
    {
      name = "rewrite-rule-set-api-emd"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = "/emd/.*"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    },
    {
      name = "rewrite-rule-set-api-io"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable = "var_uri_path"
              # In production environment, we don't want to allow access to shared paths (no microservices are exposed)
              pattern     = var.env_short != "p" ? "(idpay/.*|idpay-itn/.*|shared/.*)" : "(idpay/.*|idpay-itn/.*)"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    },
    {
      name = "rewrite-rule-set-platform"
      rewrite_rules = [
        {
          name          = "http-allow-path"
          rule_sequence = 1
          conditions = [
            {
              variable    = "var_uri_path"
              pattern     = var.env == "prod" ? "___never_match___" : "/platform-influxdb/.*"
              ignore_case = true
              negate      = true
            }
          ]
          request_header_configurations  = []
          response_header_configurations = []
          url = {
            path         = "notfound"
            query_string = null
          }
        }
      ]
    }
  ]

  # TLS
  identity_ids = [azurerm_user_assigned_identity.appgateway.id]

  alerts_enabled = var.app_gateway_alerts_enabled

  action = [
    {
      action_group_id    = azurerm_monitor_action_group.slack.id
      webhook_properties = null
    },
    {
      action_group_id    = azurerm_monitor_action_group.core_send_to_opsgenie.id # Opsgenie
      webhook_properties = null
    }
  ]

  # metrics docs
  # https://docs.microsoft.com/en-us/azure/azure-monitor/essentials/metrics-supported#microsoftnetworkapplicationgateways
  monitor_metric_alert_criteria = {

    compute_units_usage = {
      description   = "Abnormal compute units usage, probably an high traffic peak"
      frequency     = "PT5M"
      window_size   = "PT15M"
      severity      = 4
      auto_mitigate = true

      criteria = []
      dynamic_criteria = [
        {
          aggregation       = "Average"
          metric_name       = "ComputeUnits"
          operator          = "GreaterOrLessThan"
          alert_sensitivity = "Low"
          # todo after api app migration change to High
          evaluation_total_count   = 2
          evaluation_failure_count = 2
          dimension                = []
        }
      ]
    }

    backend_pools_status = {
      description   = "One or more backend pools are down, check Backend Health on Azure portal"
      frequency     = "PT5M"
      window_size   = "PT5M"
      severity      = 0
      auto_mitigate = true

      criteria = [
        {
          aggregation = "Average"
          metric_name = "UnhealthyHostCount"
          operator    = "GreaterThan"
          threshold   = 0
          dimension   = []
        }
      ]
      dynamic_criteria = []
    }

    total_requests = {
      description   = "Traffic is raising"
      frequency     = "PT5M"
      window_size   = "PT15M"
      severity      = 4
      auto_mitigate = true

      criteria = []
      dynamic_criteria = [
        {
          aggregation              = "Total"
          metric_name              = "TotalRequests"
          operator                 = "GreaterThan"
          alert_sensitivity        = "Medium"
          evaluation_total_count   = 1
          evaluation_failure_count = 1
          dimension                = []
        }
      ]
    }

    failed_requests = {
      description   = "Abnormal failed requests"
      frequency     = "PT5M"
      window_size   = "PT5M"
      severity      = 1
      auto_mitigate = true

      criteria = []
      dynamic_criteria = [
        {
          aggregation              = "Total"
          metric_name              = "FailedRequests"
          operator                 = "GreaterThan"
          alert_sensitivity        = "Medium"
          evaluation_total_count   = 4
          evaluation_failure_count = 4
          dimension                = []
        }
      ]
    }

  }

  tags = merge(
    module.tag_config.tags,
    {
      "grafana" = "yes"
    }
  )
}
