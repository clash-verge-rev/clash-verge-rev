import type { TranslationKey } from '@/types/generated/i18n-keys'

export const builtinProxyPolicies = ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS']

export const PROXY_POLICY_LABEL_KEYS: Partial<Record<string, TranslationKey>> =
  {
    DIRECT: 'proxies.components.enums.policies.DIRECT',
    REJECT: 'proxies.components.enums.policies.REJECT',
    'REJECT-DROP': 'proxies.components.enums.policies.REJECT-DROP',
    PASS: 'proxies.components.enums.policies.PASS',
  }
