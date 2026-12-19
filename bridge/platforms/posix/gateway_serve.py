"""Confirm the existing HTTPS mapping. Never create or change a Serve rule."""
import json
import subprocess


def check_mapping(origin, path):
    result = subprocess.run(['tailscale', 'serve', 'status', '--json'], capture_output=True,
                            check=True, timeout=8)
    config = json.loads(result.stdout)
    host = origin.removeprefix('https://') + ':443'
    rules = [config, *config.get('Foreground', {}).values()]
    mapped = []
    for rule in rules:
        if rule.get('AllowFunnel', {}).get(host):
            raise ValueError('请先关闭 Funnel')
        route = rule.get('Web', {}).get(host, {}).get('Handlers', {}).get('/')
        if route:
            mapped.append(route.get('Proxy'))
    if mapped not in (['unix:' + str(path)], ['unix://' + str(path)]):
        raise ValueError('Serve HTTPS 根路径未唯一映射到当前网关套接字')
