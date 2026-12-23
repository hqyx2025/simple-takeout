"""本机独立答辩环境，需 Docker、JDK 25、DevEco 和本机 .env 中的邮件、地图配置。

先用 JDK 25 打包 server 下的 takeout-app 和 takeout-gateway。
运行 up 启动本机网关与独立数据卷，install 安装独立调试包，stop 停止并保留数据。
登录页连点三次版本号选择角色。支付密码仅存于本机 private.json。
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
ROLES = ('USER', 'MERCHANT', 'ADMIN', 'RIDER')
# 与 DataSeeder.seedUsers、ensureAdminUser、ensureRiderUser 保持一致。
ACCOUNTS = [(1, '13800138000', 0), (3, '13600136000', 1), (6, '13100131000', 2),
            (7, '13300133000', 3), (2, '13900139000', 0)]


class Defense:
    def __init__(self, check=False):
        self.name = 'takeout-defense-check' if check else 'takeout-defense'
        self.port = 18089 if check else 18087
        self.folder = ROOT / 'TemporaryCacheStorage' / self.name
        self.folder.mkdir(exist_ok=True, parents=True)
        self.login = self.folder / 'quick-login.local.json'
        self.state = self.folder / 'private.json'
        self.docker = ['docker', 'compose', '-p', self.name, '-f', 'docker-compose.defense.yml']
        host = subprocess.check_output(['docker', 'context', 'inspect', '--format',
            '{{.Endpoints.docker.Host}}'], text=True).strip()
        if os.getenv('DOCKER_HOST') or not host.startswith(('npipe://', 'unix://')):
            raise RuntimeError('答辩环境仅支持本机 Docker 引擎')
        if not self.state.exists():
            if subprocess.check_output(['docker', 'volume', 'ls', '-q', '--filter',
                                        'label=com.docker.compose.project=' + self.name]).strip():
                raise RuntimeError('已有数据卷缺少匹配的本机配置，请保留原卷并恢复 private.json')
            keys = {f'DEFENSE_{key}': base64.b64encode(secrets.token_bytes(32)).decode()
                    for key in ('JWT', 'VERIFICATION', 'ASSISTANT', 'WALLET', 'PERSONAL', 'INDEX')}
            keys.update(DEFENSE_ROOT=secrets.token_hex(24), DEFENSE_DB=secrets.token_hex(24),
                        DEFENSE_ADMIN=secrets.token_urlsafe(24), paymentPassword=str(secrets.randbelow(900000)+100000))
            with self.state.open('x', encoding='utf8') as f:
                json.dump(keys, f)
        private = json.loads(self.state.read_text('utf8'))
        self.payment = private.pop('paymentPassword')
        jars = Path(os.getenv('DEFENSE_JARS', ROOT / 'server')).resolve()
        self.env = dict(os.environ, **private)
        self.env.update(DEFENSE_PORT=str(self.port), DEFENSE_JARS=jars.as_posix())
        self.jars = jars
        self.http = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def compose(self, *args, query=None):
        result = subprocess.run([*self.docker, *args], cwd=ROOT, env=self.env, check=True,
                                input=query, stdout=subprocess.PIPE, text=True, encoding='utf8')
        return result.stdout.strip()

    def sql(self, query):
        return self.compose('exec', '-T', 'mysql', 'sh', '-c',
            'MYSQL_PWD="$MYSQL_PASSWORD" mysql -udefense -N -B --default-character-set=utf8mb4 takeout',
            query=query)

    def api(self, path, body=None, token=None, method=None, expect=200):
        headers = {'Content-Type': 'application/json'}
        if token:
            headers['Authorization'] = 'Bearer ' + token
        req = urllib.request.Request(f'http://127.0.0.1:{self.port}/api' + path,
            json.dumps(body).encode() if body is not None else None, headers, method=method)
        try:
            with self.http.open(req, timeout=12) as response:
                result = json.load(response)
        except urllib.error.HTTPError as error:
            result = json.load(error)
        if result.get('code') != expect:
            raise RuntimeError(f"{path}: {result.get('code')} {result.get('message')}")
        return result.get('data')

    def auth(self, account):
        return self.api('/auth/login', {**account, 'loginType': ROLES[account['role']]})['token']

    def up(self):
        for module in ('app', 'gateway'):
            jar = self.jars / f'takeout-{module}/target/takeout-{module}-1.0.0.jar'
            if not jar.is_file():
                raise RuntimeError('缺少构建产物 ' + str(jar))
        self.compose('up', '-d')
        if self.compose('port', 'gateway', '8087') != f'127.0.0.1:{self.port}':
            raise RuntimeError('网关绑定与隔离环境不符')
        for _ in range(100):
            try:
                if self.api('/categories'):
                    break
            except (OSError, ValueError, RuntimeError):
                pass
            time.sleep(2)
        else:
            raise RuntimeError('隔离服务未就绪，请检查 app 和 gateway 日志')
        if not self.login.exists():
            self.initialise()
        goods = self.api('/stores/1/goods')
        if self.sql('SELECT COUNT(*) FROM orders') == '0':
            sku = next(g for g in goods if g['id'] == 1)
            drink = next(g for g in goods if g['id'] == 4)
            if (len(goods) != 2 or [s['price'] for s in sku['specs']] != [15, 18, 21]
                    or drink['price'] != 18 or drink.get('specs')):
                raise RuntimeError('门店规格与论文案例不符，请核对本机答辩数据')
        print('本机网关', self.port, '黄焖鸡米饭', [(g['name'], g['price']) for g in goods])
        print('答辩数据保存在独立卷中。请保留本机配置目录', self.folder)

    def initialise(self):
        # 仅写本脚本专属空订单库。再次启动不会改动余额、口令、库存和用户选择。
        if self.sql("SELECT COUNT(*) FROM orders") != '0' or self.sql(
                "SELECT name FROM stores WHERE id=1 AND owner_id=3") != '黄焖鸡米饭' or self.sql(
                "SELECT COUNT(*) FROM users WHERE (id,role) IN ((1,0),(2,0),(3,1),(6,2),(7,3))") != '5':
            raise RuntimeError('拒绝改动非初始答辩库')
        cfgfile = self.folder / 'setup.local.json'
        if not cfgfile.exists() and self.sql("SELECT COUNT(*) FROM coupons WHERE name='校园满15减2'") != '0':
            raise RuntimeError('现有答辩库已初始化，请恢复匹配的快捷账号配置')
        if not cfgfile.exists():
            accounts = [dict(phone=phone, role=role, password=secrets.token_urlsafe(20))
                        for _, phone, role in ACCOUNTS]
            cfg = dict(baseUrl=f'http://10.0.2.2:{self.port}', accounts=accounts[:4],
                       fixtures=dict(alternateAccount=accounts[4], storeId=1, goodsId=4))
            cfgfile.write_text(json.dumps(cfg), encoding='utf8')
        cfg = json.loads(cfgfile.read_text('utf8'))
        queries = ['START TRANSACTION;']
        for (uid, _, role), account in zip(ACCOUNTS, cfg['accounts'] + [cfg['fixtures']['alternateAccount']]):
            salt = secrets.token_bytes(16)
            hashed = hashlib.pbkdf2_hmac('sha256', account['password'].encode(), salt, 600000)
            digest = f'pbkdf2-sha256$600000${salt.hex()}${hashed.hex()}'
            queries.append(f"UPDATE users SET password='{digest}' WHERE id={uid} AND role={role};")
        queries.append("""
            UPDATE users SET balance=300 WHERE id=1 AND role=0;
            UPDATE stores SET latitude=22.7568,longitude=108.4540,delivery_radius=10000,
                min_order=10,delivery_fee=2 WHERE id=1;
            UPDATE goods SET status=0 WHERE store_id=1 AND id NOT IN (1,4);
            UPDATE goods SET price=15,original_price=18,stock=380,sales=400 WHERE store_id=1 AND id=1;
            UPDATE goods SET price=18,original_price=21,stock=60,sales=300 WHERE store_id=1 AND id=4;
            UPDATE goods_specs SET price=CASE sort WHEN 0 THEN 15 WHEN 1 THEN 18 ELSE 21 END WHERE goods_id=1;
            UPDATE seckills SET status=0 WHERE store_id=1;
            UPDATE setmeals SET status=0 WHERE store_id=1;
            UPDATE coupons SET status=1 WHERE user_id=1 AND name<>'校园满15减2';
            INSERT INTO coupons(user_id,store_id,name,threshold,amount,status,expire_time,source,
                    create_time,expire_time_dt,create_time_dt)
                SELECT 1,1,'校园满15减2',15,2,0,NOW()+INTERVAL 30 DAY,'default',NOW(),NOW()+INTERVAL 30 DAY,NOW()
                WHERE NOT EXISTS (SELECT 1 FROM coupons WHERE user_id=1 AND name='校园满15减2');
            COMMIT;
        """)
        self.sql('\n'.join(queries))
        for user in (cfg['accounts'][0], cfg['fixtures']['alternateAccount']):
            token = self.auth(user)
            for a in self.api('/addresses', token=token):
                self.api('/addresses/'+str(a['id']), token=token, method='DELETE')
            for door, lat, lon in [('测试楼',22.7598,108.4540),('图书馆东门',22.74967,108.452009),
                                   ('图书馆西门',22.74967,108.452009)]:
                if user == cfg['fixtures']['alternateAccount'] and door != '测试楼':
                    continue
                self.api('/addresses', dict(name='学生甲' if user == cfg['accounts'][0] else '学生乙',
                    phone=user['phone'], detail='南宁学院'+door, mapAddress='南宁学院', doorDetail=door,
                    latitude=lat, longitude=lon, isDefault=int(door=='测试楼')), token)
            self.api('/cart', token=token, method='DELETE')
            if user == cfg['accounts'][0] and self.sql("SELECT IFNULL(LENGTH(payment_password_hash),0) FROM users WHERE id=1")=='0':
                self.api('/auth/payment-password', dict(loginPassword=user['password'],
                         paymentPassword=self.payment), token)
        rider = self.auth(cfg['accounts'][3])
        self.api('/rider/range/location', dict(latitude=22.7569, longitude=108.4541, address='南宁学院北门'), rider, 'PUT')
        self.api('/rider/status', {'online':1}, rider, 'PUT')
        cfgfile.replace(self.login)


def install(demo):
    """独立包名，保留日常模拟器的应用数据及快捷登录配置。"""
    tools = Path(os.getenv('DEVECO_HOME', 'C:/Program Files/Huawei/DevEco Studio'))
    sdk = tools / 'sdk'
    ui = demo.folder / 'ui'
    config = json.loads(demo.login.read_text('utf8'))
    if config['baseUrl'] != f'http://10.0.2.2:{demo.port}':
        raise RuntimeError('快捷账号与本机网关不匹配')
    for name in ('entry','hvigor','AppScope'):
        shutil.copytree(ROOT/name, ui/name, ignore=shutil.ignore_patterns('oh_modules','build','.hvigor','.cxx'),
                        dirs_exist_ok=True)
    for name in ('build-profile.json5','oh-package.json5','oh-package-lock.json5','hvigorfile.ts','local.properties'):
        if (ROOT/name).is_file():
            shutil.copy2(ROOT/name, ui/name)
    bundle = 'com.example.jiandanwaimai.defense'
    for name in ('AppScope/app.json5','entry/src/ohosTest/ets/test/UiTestHelper.ets'):
        path = ui/name
        path.write_text(path.read_text('utf8').replace('com.example.jiandanwaimai', bundle), encoding='utf8')
    for name in ('AppScope/resources/base/element/string.json','entry/src/main/resources/base/element/string.json'):
        path = ui/name
        path.write_text(path.read_text('utf8').replace('"简单外卖"', '"校园外卖答辩"'), encoding='utf8')
    login = ui / 'quick-login.local.json'
    login.write_text(json.dumps(dict(baseUrl=config['baseUrl'], accounts=config['accounts'])), encoding='utf8')
    env = dict(os.environ, DEVECO_SDK_HOME=str(sdk), TAKEOUT_UI_TEST_CONFIG=str(login))
    node = tools/'tools/node/node.exe'
    env['PATH'] = str(node.parent) + os.pathsep + env['PATH']
    subprocess.run([tools/'tools/ohpm/bin/ohpm.bat','install'], env=env, cwd=ui, check=True)
    subprocess.run([node, tools/'tools/hvigor/bin/hvigorw.js','--mode','module','-p','module=entry@default',
                    '-p','product=default','-p','requiredDeviceType=phone','assembleHap',
                    '--analyze=normal','--parallel','--incremental','--daemon'], cwd=ui, env=env, check=True)
    hdc = sdk/'default/openharmony/toolchains/hdc.exe'
    targets = [target.strip() for target in subprocess.check_output([hdc,'list','targets'], text=True).splitlines()
               if target.strip().startswith('127.0.0.1:')]
    if len(targets) != 1:
        raise RuntimeError('请保留一台本机 API 26 模拟器')
    hap = ui/'entry/build/default/outputs/default/entry-default-unsigned.hap'
    for args, expected in [(['install','-r',hap], 'install bundle successfully'),
                           (['shell','aa','start','-a','EntryAbility','-b',bundle], 'start ability successfully')]:
        output = subprocess.check_output([hdc,'-t',targets[0],*args], text=True)
        print(output)
        if expected not in output:
            raise RuntimeError('模拟器安装或启动失败')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('up','install','stop','status'))
    args = parser.parse_args()
    demo = Defense()
    if args.action == 'up':
        demo.up()
    elif args.action == 'install':
        install(demo)
    else:
        print(demo.compose('ps' if args.action == 'status' else 'stop'))
