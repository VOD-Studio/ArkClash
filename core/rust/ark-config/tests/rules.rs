use ark_config::rules::AddedRules;
use serde_json::json;

#[test]
fn mapped_exits_disabled_rules_and_missing_match_are_atomic() {
    let mut settings: AddedRules = serde_json::from_value(json!({
        "revision": "a",
        "rules": [
            {"id":"a", "kind":"DOMAIN", "payload":"disabled.test", "target":"DIRECT"},
            {"id":"b", "kind":"IP-CIDR", "payload":"192.0.2.0/24", "target":"MATCH", "source":true, "noResolve":true}
        ],
        "profiles": [{
            "profile":"p", "revision":"b", "disabled":["a"],
            "exitTargets":[{"name":"Media", "target":"Node"}],
            "rules":[
                {"id":"c", "kind":"DOMAIN", "payload":"mapped.test", "target":"Media", "customExit":true},
                {"id":"d", "kind":"RULE-SET", "payload":"demo", "target":"Missing", "customExit":true}
            ]
        }]
    })).unwrap();
    let mut config = json!({"proxies":[{"name":"Node"}],"proxy-groups":[{"name":"Media"}],"rules":["MATCH,REJECT", "MATCH,Media"]});
    let original = config.clone();
    settings.profiles[0].match_target = "Gone".into();
    assert_eq!(
        settings.prepend(config.as_object_mut().unwrap(), "p", false),
        Err("added_rules_match_target")
    );
    assert_eq!(config, original);
    settings.profiles[0].match_target.clear();
    settings
        .prepend(config.as_object_mut().unwrap(), "p", false)
        .unwrap();
    assert_eq!(
        config["rules"],
        json!([
            "DOMAIN,mapped.test,Node",
            "RULE-SET,__arkclash_ruleset_demo,Media",
            "IP-CIDR,192.0.2.0/24,Media,no-resolve,src",
            "MATCH,REJECT",
            "MATCH,Media"
        ])
    );
}

#[test]
fn implicit_exits_inherit_the_last_match_target_without_its_parameters() {
    let settings: AddedRules = serde_json::from_value(json!({
        "revision":"a",
        "rules":[
            {"id":"legacy","kind":"DOMAIN","payload":"one.test","target":"MATCH"},
            {"id":"named","kind":"DOMAIN","payload":"two.test","target":"Gone","customExit":true}
        ]
    }))
    .unwrap();
    for (line, expected) in [
        ("match,REJECT", "REJECT"),
        (" MaTcH , Group A ,no-resolve", "Group A"),
        ("MATCH,Group A,src", "Group A"),
    ] {
        let mut doc = json!({
            "proxy-groups":[{"name":"Group A"}],
            "rules":["MATCH,DIRECT",line,"DOMAIN-REGEX,^a,b$,REJECT"]
        });
        settings
            .prepend(doc.as_object_mut().unwrap(), "p", false)
            .unwrap();
        assert_eq!(doc["rules"][0], format!("DOMAIN,one.test,{expected}"));
        assert_eq!(doc["rules"][1], format!("DOMAIN,two.test,{expected}"));
        assert_eq!(doc["rules"][3], line);
    }
    let mut missing = json!({"rules":["MATCH,REJECT", "match,missing"]});
    assert_eq!(
        settings.prepend(missing.as_object_mut().unwrap(), "p", false),
        Err("added_rules_match_target")
    );
}
