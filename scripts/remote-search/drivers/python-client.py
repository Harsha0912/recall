import asyncio
import importlib.metadata
import json
import logging
import sys
from urllib.parse import parse_qs, urlparse
import httpx
from mcp.client.auth import OAuthClientProvider
from mcp.shared.auth import OAuthClientMetadata
from mcp.client.streamable_http import streamable_http_client
from mcp import ClientSession

logging.disable(logging.CRITICAL)


class Volatile:
    client = None
    token = None

    async def get_tokens(self):
        return self.token

    async def set_tokens(self, token):
        self.token = token

    async def get_client_info(self):
        return self.client

    async def set_client_info(self, client):
        self.client = client


async def verify(endpoint, enabled):
    base = urlparse(endpoint)
    if not __debug__ or not base.port or endpoint != f'http://127.0.0.1:{base.port}/mcp':
        raise ValueError("Use the generated loopback endpoint with checks enabled")
    redirect = 'http://127.0.0.1:8091/recall-demo'
    oauth_reply = {}

    async def approve(url):
        parsed = urlparse(url)
        assert parsed.netloc == base.netloc and parsed.scheme == base.scheme and parsed.path == '/authorize'
        async with httpx.AsyncClient(trust_env=False, follow_redirects=False, timeout=5) as control:
            result = await control.get(url)
            assert result.status_code == 303
            returned = urlparse(result.headers['location'])
            assert returned._replace(query='').geturl() == redirect
            oauth_reply.update(parse_qs(returned.query, strict_parsing=True))

    async def receive():
        return (oauth_reply['code'][0], oauth_reply['state'][0])

    state = Volatile()
    config = OAuthClientMetadata(
        client_name='Independent generated-data client',
        redirect_uris=[redirect], response_types=['code'],
        grant_types=['authorization_code'], token_endpoint_auth_method='none',
        scope='recall.demo.search'
    )
    auth = OAuthClientProvider(endpoint, config, state, approve, receive, timeout=8)
    ret = {'implementation': 'Python MCP SDK', 'version': importlib.metadata.version('mcp'), 'speech': enabled}
    async with httpx.AsyncClient(auth=auth, trust_env=False, follow_redirects=False,
                                 timeout=8) as session:
        async with streamable_http_client(endpoint, http_client=session, terminate_on_close=False) as (reader, writer, _):
            async with ClientSession(reader, writer) as client:
                response = await client.initialize()
                assert response.serverInfo.name == 'recall-generated'
                ret['versionNegotiated'] = response.protocolVersion
                tools = await client.list_tools()
                assert [x.name for x in tools.tools] == ['search']
                ret['discovered'] = len(tools.tools)
                for key, kind, count, expected, absent in [
                    ('checkout', 'screen', 1, 'retry queue', 'cobalt'),
                    ('migration', 'screen', 1, '[REDACTED:', 'demo7kx9pq'),
                    ('cobalt', 'screen', 0, 'results', 'Vault'),
                    ('windward','screen',0,'results','Thursday'),
                    ('windward','audio',1 if enabled else -1,'Thursday' if enabled else 'disabled',
                     'cobalt' if enabled else 'Thursday'),
                ]:
                    result = await client.call_tool('search', arguments={'q': key,'kind': kind})
                    text = result.content[0].text
                    assert expected in text and absent not in text
                    assert bool(result.isError) == (count < 0)
                    if count >= 0:
                        assert len(json.loads(text)['results']) == count
                    ret[key+'-'+kind] = count
    assert state.client and state.token
    async with httpx.AsyncClient(trust_env=False,timeout=6) as http:
        rev = await http.post(base._replace(path='/revoke').geturl(),
                        data={'client_id':state.client.client_id,'token':state.token.access_token})
        assert rev.status_code==200
        after = await http.post(endpoint,headers={'Authorization':f'Bearer {state.token.access_token}',
                        'Accept':'application/json, text/event-stream'},
                        json={'id':11,'jsonrpc':'2.0','method':'tools/list'})
        assert after.status_code==401
    ret.update(revoked=True,passed=True)
    return ret


def brief(ex):
    if hasattr(ex, 'exceptions'):
        return [brief(part) for part in ex.exceptions]
    import traceback
    frames = traceback.extract_tb(ex.__traceback__)
    return {'error':type(ex).__name__,'locations':[(f.name, f.lineno) for f in frames[-3:]]}


try:
    print(json.dumps(asyncio.run(asyncio.wait_for(verify(sys.argv[1], sys.argv[2]=='yes'),20))))
except Exception as ex:
    print(json.dumps(brief(ex)),file=sys.stderr)
    sys.exit(1)
