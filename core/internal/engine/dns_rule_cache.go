package engine

import (
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

type providerNamesSource interface {
	ProviderNames() []string
}

// dnsRuleCacheState 保存本代配置下被 DNS 引用的 rule-provider 集合及对应的解析器实例。
// 发布后只读，通过 atomic.Pointer 整份替换，回调在锁外只读且不接触全局变量 resolver.DefaultResolver。
type dnsRuleCacheState struct {
	resolver resolver.Resolver
	deps     map[string]struct{}
}

func addDNSProviderNames(dst map[string]struct{}, source any) {
	if named, ok := source.(providerNamesSource); ok {
		for _, name := range named.ProviderNames() {
			if name != "" {
				dst[name] = struct{}{}
			}
		}
	}
}

func collectDNSRuleProviderNames(c *config.DNS) map[string]struct{} {
	names := make(map[string]struct{})
	if c == nil || !c.Enable {
		return names
	}
	for _, policy := range c.NameServerPolicy {
		addDNSProviderNames(names, policy.Matcher)
	}
	for _, policy := range c.ProxyServerPolicy {
		addDNSProviderNames(names, policy.Matcher)
	}
	if c.FakeIPSkipper != nil {
		for _, matcher := range c.FakeIPSkipper.Host {
			addDNSProviderNames(names, matcher)
		}
		for _, rule := range c.FakeIPSkipper.Rules {
			addDNSProviderNames(names, rule)
		}
	}
	for _, matcher := range c.FallbackDomainFilter {
		addDNSProviderNames(names, matcher)
	}
	for _, matcher := range c.FallbackIPFilter {
		addDNSProviderNames(names, matcher)
	}
	return names
}

func (e *Engine) ensureDNSRuleCacheWatchLocked() {
	if e.dnsRuleSub != nil {
		return
	}
	e.dnsRuleSub = tunnel.Tunnel.RuleUpdateCallback().Register(e.onDNSRuleProviderUpdated)
}

func (e *Engine) stopDNSRuleCacheWatchLocked() {
	e.dnsRuleCache.Store(nil)
	if e.dnsRuleSub != nil {
		_ = e.dnsRuleSub.Close()
		e.dnsRuleSub = nil
	}
}

// publishDNSRuleCacheLocked 在 executor.ApplyConfig 返回后发布本代 DNS 规则集依赖表。
// ApplyConfig 到发布之间的极短窗口内若已有异步加载完成，顺带清一次本代缓存以消除时序缝隙。
func (e *Engine) publishDNSRuleCacheLocked(cfg *config.Config, r resolver.Resolver) {
	if cfg == nil || r == nil {
		e.dnsRuleCache.Store(nil)
		return
	}
	deps := collectDNSRuleProviderNames(cfg.DNS)
	if len(deps) == 0 {
		e.dnsRuleCache.Store(nil)
		return
	}
	e.dnsRuleCache.Store(&dnsRuleCacheState{resolver: r, deps: deps})
	r.ClearCache()
}

// updateDNSRuleCacheResolverLocked 在热修改通用设置重建解析器或失败回滚时同步切换解析器引用。
func (e *Engine) updateDNSRuleCacheResolverLocked(r resolver.Resolver) {
	prev := e.dnsRuleCache.Load()
	if prev == nil || len(prev.deps) == 0 {
		return
	}
	e.dnsRuleCache.Store(&dnsRuleCacheState{resolver: r, deps: prev.deps})
}

func (e *Engine) onDNSRuleProviderUpdated(item P.RuleProvider) {
	if item == nil {
		return
	}
	state := e.dnsRuleCache.Load()
	if state == nil || state.resolver == nil {
		return
	}
	if _, ok := state.deps[item.Name()]; ok {
		// 只清 DNS 上游解析缓存，不调用 FlushFakeIP，避免打断已有海外连接的 Fake-IP 映射。
		state.resolver.ClearCache()
	}
}
