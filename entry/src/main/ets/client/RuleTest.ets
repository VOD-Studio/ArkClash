import { http } from '@kit.NetworkKit';
import { call } from './Controller';

export interface RuleTestResult {
  target: string;
  host: string;
  port: number;
  mode: string;
  ruleType: string;
  rulePayload: string;
  ruleIndex: number;
  ruleTotal: number;
  adapter: string;
  chain: string[];
  resolvedIp: string;
  dnsMode: string;
  dnsError: string;
  blocked: boolean;
  direct: boolean;
  delay: number;
  bootId: string;
  revision: number;
}

export interface RuleTestPayload {
  target: string;
  resolveDns: boolean;
}

export async function runRuleTest(filesDir: string, target: string,
  resolveDns: boolean = true): Promise<RuleTestResult> {
  const payload: RuleTestPayload = { target: target.trim(), resolveDns: resolveDns };
  const raw = await call(filesDir, http.RequestMethod.POST, '/arkclash/rule-test', JSON.stringify(payload), 8000);
  const parsed = JSON.parse(raw) as RuleTestResult;
  if (parsed === null || typeof parsed !== 'object' || typeof parsed.host !== 'string') {
    throw new Error('rule_test_invalid_data');
  }
  return {
    target: typeof parsed.target === 'string' ? parsed.target : target.trim(),
    host: parsed.host,
    port: typeof parsed.port === 'number' ? parsed.port : 443,
    mode: typeof parsed.mode === 'string' ? parsed.mode : '',
    ruleType: typeof parsed.ruleType === 'string' ? parsed.ruleType : '',
    rulePayload: typeof parsed.rulePayload === 'string' ? parsed.rulePayload : '',
    ruleIndex: typeof parsed.ruleIndex === 'number' ? parsed.ruleIndex : 0,
    ruleTotal: typeof parsed.ruleTotal === 'number' ? parsed.ruleTotal : 0,
    adapter: typeof parsed.adapter === 'string' ? parsed.adapter : '',
    chain: Array.isArray(parsed.chain) ? parsed.chain : [],
    resolvedIp: typeof parsed.resolvedIp === 'string' ? parsed.resolvedIp : '',
    dnsMode: typeof parsed.dnsMode === 'string' ? parsed.dnsMode : '',
    dnsError: typeof parsed.dnsError === 'string' ? parsed.dnsError : '',
    blocked: parsed.blocked === true,
    direct: parsed.direct === true,
    delay: typeof parsed.delay === 'number' ? parsed.delay : 0,
    bootId: typeof parsed.bootId === 'string' ? parsed.bootId : '',
    revision: typeof parsed.revision === 'number' ? parsed.revision : 0
  };
}
