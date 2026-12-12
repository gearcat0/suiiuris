# Generates the slide deck "Suiiuris: a friendly society on chain" into project/:
# deck.json (index), deck.css (shared styles) and one HTML file per slide.
#   python3 talk/gen.py
import json,os
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'project')
os.makedirs(R+'/slides',exist_ok=True)
order=[];S={}
def slide(id,cls,body,notes):
    order.append(id)
    S[id]=f'<section id="{id}" class="{cls}" data-transition="fade">\n{body.strip()}\n<aside>{notes}</aside>\n</section>\n'
A='<span class="alice">Alice</span>';B='<span class="bob">Bob</span>';C='<span class="carol">Carol</span>'
def tx(rows):
    h='<table class="tx"><tr><th style="width:8%">No.</th><th style="width:10%">From</th><th style="width:18%">Call</th><th style="width:64%">What it does</th></tr>'
    for n,w,c,d in rows:h+=f'<tr><td>{n}</td><td>{w}</td><td><b>{c}</b></td><td>{d}</td></tr>'
    return h+'</table>'
def cards(items,cls='cards'):
    return f'<div class="{cls}">'+''.join(f'<div class="card"><p class="kicker">{k}</p><p class="ctxt">{t}</p></div>' for k,t in items)+'</div>'

slide('cover','cover','''
<p class="kicker">A MUTUAL AID SOCIETY FOR SOUSPLI</p>
<h1 class="display">Suiiuris</h1>
<p class="lede center">A friendly society whose money sits in a contract and whose votes are signed letters.</p>
<p class="meta">Experimental · Sepolia testnet · December 2026</p>
''','Suiiuris is a small experiment: a mutual aid society run by its members, with the fund held by a contract and every vote cast as a Souspli letter. Everything shown here ran on the Sepolia testnet. Nothing of value is at stake.')

slide('society','','''
<h2 class="title">The friendly society</h2>
'''+cards([('A COMMON FUND','Members pay in. The fund belongs to them, not to a company.'),('HELP ON CALL','A member in trouble draws on the fund, and the others are obliged to help.'),('SELF-RULE','Members admit each other, choose their officers and settle their own disputes.')])+'''
<p class="caption">Friendly societies were how working people in Britain insured each other from the eighteenth century, long before state welfare.</p>
''','The idea is old. A friendly society is a club with a common fund. You pay in, you can draw on it when you are in trouble, and the members run it themselves. Suiiuris keeps those three parts and changes only where the fund is kept and how the members vote.')

slide('stuck','','''
<h2 class="title">The trouble it is for</h2>
<div class="two">
<p class="lede">Your card stops working at the till.</p>
<ul class="pts">
<li>A member nearby pays the bill for you, by PromptPay.</li>
<li>Once the payment is agreed, the society pays that member back in USDT.</li>
<li>You repay the society, with a small fee.</li>
</ul>
</div>
<p class="caption">Everyone in one society lives in the same area, so somebody is always close enough to pay.</p>
''','This is the one case the society serves. A member is stuck: a card is declined. Another member pays the bill with a local bank transfer, here PromptPay. The society makes the payer whole from the fund, and the member who was helped repays with a small fee.')

def flow(items):
    return '<div class="flow">'+''.join(f'<div class="step"><p class="num">{i:02d}</p><h3 class="sh">{h}</h3><p class="stxt">{t}</p></div>' for i,(h,t) in enumerate(items,1))+'</div>'
slide('payment','','''
<h2 class="title">One payment, start to finish</h2>
'''+flow([('Request','Alice asks for an amount. Her collateral is locked behind it.'),('Claim','Bob volunteers. If nobody does within 10 minutes, a member is picked.'),('Pay','Bob pays the bill off chain and files a receipt.'),('Confirm','Alice agrees, or the society rules. Bob is credited the amount.'),('Repay','Alice repays the amount plus 2% within 14 days. Bob earns a 2% reward.')])+'''
<p class="caption">If Alice does not repay, the locked collateral is seized and she is suspended.</p>
''','Five steps. The request locks collateral. A member claims it, or is assigned if nobody volunteers. The payer pays off chain and files a receipt. Once the payment is confirmed the payer is credited. The requester then has fourteen days to repay with the fee, and the payer earns a reward out of that fee.')

slide('protocol','divider','''
<x-shape kind="ellipse" class="moon"></x-shape>
<h2 class="title">The protocol</h2>
<p class="lede center">Collateral, a request, and a way to agree on what happened off chain.</p>
''','Three parts to the protocol: what stands behind a request, how a request moves, and how the society decides whether an off-chain payment really happened.')

slide('collateral','','''
<h2 class="title">Collateral and pledges</h2>
<div class="two">
<ul class="pts">
<li>Every member deposits the same amount: 500 USDT.</li>
<li>A member can request up to her free collateral.</li>
<li>A member may pledge collateral to chosen members, to several at once.</li>
<li>Locks are taken when a request is made: first come, first served, never overdrawn.</li>
</ul>
<div class="card">
<p class="kicker">AN EXAMPLE</p>
<p class="ctxt"><b>Charlie asks for 750.</b> He has 500 of his own, and David has pledged him 250.</p>
<p class="ctxt gap">David has also pledged his whole 500 to Nancy and to Mike. Whoever asks first gets it.</p>
</div>
</div>
''','Collateral is what makes a request safe for the society. Each member deposits the same amount. A pledge lets a chosen member borrow against your collateral as well as their own. The same collateral can be pledged to several people, but it is locked only once, when a request is actually made.')

def tbl(head,widths,rows,cls='tx'):
    h=f'<table class="{cls}"><tr>'+''.join(f'<th style="width:{w}%">{x}</th>' for x,w in zip(head,widths))+'</tr>'
    for r in rows:h+='<tr>'+''.join(f'<td>{x}</td>' for x in r)+'</tr>'
    return h+'</table>'
slide('lifecycle','','''
<h2 class="title">The states of a request</h2>
'''+tbl(['State','Reached by','What it means'],[16,30,54],[
('<b>Open</b>','request','Collateral is locked. The request waits for a payer.'),
('<b>Taken</b>','claim, or assign after 10 minutes','A member has 30 minutes to pay.'),
('<b>Receipted</b>','submitReceipt','The payer says the bill is paid.'),
('<b>Confirmed</b>','acknowledge, or a decision','The payer is credited. The requester owes amount plus fee.'),
('<b>Repaid</b>','repay','Locks are released and the payer earns the reward.'),
('<b>Seized</b>','seize, after 14 days unpaid','Collateral is taken: the requester’s first, then her pledgers’.'),
('<b>Settled</b>','repay on a seized request','Pledgers are made whole and the requester is restored.'),
('<b>Cancelled</b>','cancel','The requester withdrew it before anyone paid.')])+'''
<p class="caption">A payer who misses the pay window loses 5 USDT and the request reopens. A false receipt costs 25 USDT.</p>
''','Every request is in exactly one of these states. The usual path is Open, Taken, Receipted, Confirmed, Repaid. Seized and Settled are the default path. The penalties keep payers honest: a small one for not showing up, a larger one for a receipt the society rejects.')

slide('truth','','''
<h2 class="title">Deciding whether a payment happened</h2>
<div class="cards">
<div class="card"><p class="num">1</p><h3 class="sh">The requester says so</h3><p class="ctxt">She carries the debt, so her word settles it. No vote is needed.</p></div>
<div class="card"><p class="num">2</p><h3 class="sh">The committee rules</h3><p class="ctxt">Two of three committee letters pass a decision. It then waits out a veto window.</p></div>
<div class="card"><p class="num">3</p><h3 class="sh">The members decide</h3><p class="ctxt">A fifth of members, and never fewer than two, can veto. More than half can decide anything outright.</p></div>
</div>
<p class="caption">Proofs over a bank’s own receipt, by TLSNotary or DKIM, could later replace the committee for the payments they cover.</p>
''','The payment is off chain, so the chain cannot see it. Its truth is a matter of agreement, in three strengths. The requester’s own acknowledgement is enough. Failing that, a committee rules and the members can veto. And a majority of members can overrule both.')

slide('letters','','''
<h2 class="title">Letters are the votes</h2>
<div class="two">
<ul class="pts">
<li>A vote is a Souspli letter, signed with the member’s Ethereum key.</li>
<li>It names the chain, the society, the decision and a stance: for or veto.</li>
<li>Anyone may relay it, so voters need no gas.</li>
<li>The Assembly checks the signature and counts one voice per member.</li>
</ul>
<div class="letter">
<p class="lkick">LETTER · AID-VOICE</p>
<p class="lword">Veto</p>
<p class="lrow">decision 711caf1d…321b1828</p>
<p class="lrow">society 0xf1d2145d…a73483</p>
<p class="lrow">chain 11155111</p>
<p class="lsig">Signed by Carol, 11 December 2026</p>
</div>
</div>
<p class="caption">Because a letter names its chain, society and decision, it cannot be replayed elsewhere or relabelled.</p>
''','This is the link to Souspli. A vote is an ordinary Souspli letter. The contract verifies the same signature the Souspli app verifies, and rebuilds the letter’s manifest to check what was signed. The card on the right is a real letter from the test run: Carol’s veto.')

slide('admission','','''
<h2 class="title">Admission: one passport, one member</h2>
'''+cards([('THE RULE','The society stores its rule, for example: passport, age 18 or over, Thai nationality.'),('THE PROOF','An applicant’s Souspli passport-proof letter shows age and nationality without showing the passport.'),('THE NULLIFIER','Each passport gives one value. The society refuses a value it has already seen.')])+'''
<p class="caption">In this version the committee checks the proof and admits by decision, which members can veto. An on-chain verifier can replace it later.</p>
''','Admission enforces nationality and age. Souspli already has passport-proof letters, which are zero-knowledge proofs bound to the applicant’s address. In this first version the committee checks that letter and vouches for it on chain. The verifier is a separate contract so it can be swapped for one that checks the proof itself.')

slide('treasury','','''
<h2 class="title">The treasury</h2>
<div class="bands">
<div class="band idle"><p class="bnum">2,500</p><p class="btxt">USDT idle, ready for payouts</p></div>
<div class="band aave"><p class="bnum">2,500</p><p class="btxt lite">USDT on Aave, earning interest</p></div>
</div>
<ul class="pts top">
<li>Anyone can call rebalance to restore the half-and-half split.</li>
<li>A payout larger than the idle balance pulls the rest out of Aave.</li>
<li>Fees above rewards, penalties and interest form the reserve: the loss buffer.</li>
</ul>
<p class="caption">The example is ten members with 500 USDT each.</p>
''','About half the pool earns interest on Aave and half stays idle for payouts. Rebalancing is open to anyone. The reserve is whatever the society holds beyond what it owes members, and it absorbs losses.')

slide('contracts','','''
<h2 class="title">The contracts</h2>
'''+cards([('MUTUALAIDSOCIETY','The money: members, collateral, pledges, requests and the treasury.'),('ASSEMBLY','The decisions: counts letters, applies vetoes, executes rulings.'),('COMMITTEEATTESTEDVERIFIER','Eligibility: records each admission and its passport nullifier.'),('SOCIETYTIMELOCK','A one-day delay in front of every administrative action.'),('ADMIN SAFE','Schedules and executes administrative actions. Can pause at once.'),('SOUSPLILETTER','A library that verifies a Souspli letter on chain.')],'cards six')+'''
<p class="caption">The Society and the Assembly are upgradeable, each behind its own proxy.</p>
''','Six pieces. The Society holds the money. The Assembly holds the voting, in a contract of its own, which also keeps each under the code size limit. The verifier is replaceable. The timelock and the Safe are the administration. The letter library is what lets Solidity read a Souspli letter.')

slide('control','','''
<h2 class="title">Who can change what</h2>
<div class="chain">
<div class="card link"><p class="kicker">ADMIN SAFE</p><p class="ctxt">Schedules an action.</p></div>
<x-shape kind="arrow-right" class="arr"></x-shape>
<div class="card link"><p class="kicker">TIMELOCK</p><p class="ctxt">Holds it for one day.</p></div>
<x-shape kind="arrow-right" class="arr"></x-shape>
<div class="card link"><p class="kicker">SOCIETY AND ASSEMBLY</p><p class="ctxt">Upgrades, parameters, verifier, Aave settings, unpausing.</p></div>
</div>
<ul class="pts top">
<li>Members can cancel a scheduled action with veto letters.</li>
<li>Pausing is immediate. Unpausing waits the day.</li>
<li>No plain key holds any role: the Safe itself created every contract.</li>
</ul>
''','Administration follows the usual good practice. A Safe proposes, a timelock delays, and only then does anything change. The members’ veto reaches the timelock too: the Assembly can cancel a scheduled operation. The deployer key was only ever an owner of the Safe.')

slide('sepolia','divider','''
<x-shape kind="ellipse" class="moon"></x-shape>
<h2 class="title">On Sepolia</h2>
<p class="lede center">59 transactions in 31 minutes on 11 December 2026. All of them succeeded.</p>
''','The rest of the talk walks through every transaction of the test run, in order. Alice, Bob and Carol are three throwaway test accounts. They are also the committee, with a threshold of two.')

slide('setup','','''
<h2 class="title">Setting up: transactions 1 to 10</h2>
'''+tx([('1','Deployer','createProxyWithNonce','Creates the admin Safe, with one owner'),('2','Deployer','execTransaction','The Safe creates the timelock and the Society implementation'),('3','Deployer','execTransaction','The Safe creates the Assembly implementation and the verifier'),('4','Deployer','execTransaction','The Safe creates both proxies, each with a ProxyAdmin the timelock owns'),('5 to 10','Deployer','transfers and mint','0.01 ETH and 2,000 test USDT each for '+A+', '+B+' and '+C)])+'''
<p class="caption">The deployer key only signs as owner of the Safe. It holds no role in any contract.</p>
''','Deployment and funding are the unremarkable part. One transaction makes the Safe, three Safe transactions create the contracts, and six more give the three test members gas money and test USDT from Aave’s faucet.')

slide('admit-alice','','''
<h2 class="title">Admitting the first member: 11 to 17</h2>
'''+tx([('11',A,'propose','Opens a decision: admit Alice, with her passport nullifier'),('12',B,'submitLetters','Relays Alice’s letter in favour, as a committee member'),('13',B,'submitLetters','Relays his own letter: two of three, so it passes and the veto window opens'),('14',B,'execute','Ten minutes later, with no veto, the admission takes effect'),('15',A,'approve','Resets her USDT allowance to zero, as Tether requires'),('16',A,'approve','Lets the society draw her USDT'),('17',A,'join','Deposits 500 USDT. She is the first member')])+'''
<p class="caption">With no members yet, the committee decides alone and has to wait out the veto window.</p>
''','The first admission is the only one that goes the long way round. Two committee letters pass the decision, then it waits out the veto window, which is ten minutes on this deployment, and only then is executed. Alice then approves and joins.')

slide('admit-others','','''
<h2 class="title">Admitting Bob and Carol: 18 to 28</h2>
'''+tx([('18',A,'propose','Opens a decision: admit Bob'),('19',B,'submitLetters','Relays Alice’s letter. One member of one is a majority: executed at once'),('20, 21',B,'approve','Resets his allowance, then lets the society draw his USDT'),('22',B,'join','Deposits 500 USDT'),('23',A,'propose','Opens a decision: admit Carol'),('24',B,'submitLetters','Relays Alice’s letter in favour'),('25',B,'submitLetters','Relays his own letter: two members of two, executed at once'),('26, 27',C,'approve','Resets her allowance, then lets the society draw her USDT'),('28',C,'join','Deposits 500 USDT. The society now holds 1,500')])+'''
<p class="caption">A majority of members executes a decision immediately, with no veto window.</p>
''','Once there is a member, the members decide. Alice alone is a majority of one, so her single letter admits Bob. Then Alice and Bob together admit Carol. This is how a society bootstraps, and it is also a known limit: a very small society is ruled by very few.')

slide('covered','','''
<h2 class="title">The first covered payment: 29 to 37</h2>
'''+tx([('29',A,'rebalance','Tries to put half the pool on Aave. Aave refuses, so the funds stay idle'),('30',C,'setPledge','Lets Alice draw up to 250 USDT of Carol’s collateral'),('31',A,'request','Request 1: 600 USDT, 500 on her own collateral and 100 on Carol’s'),('32',B,'claim','Volunteers to pay'),('33',B,'submitReceipt','Says he has paid, and files the hash of his receipt'),('34',A,'acknowledge','Agrees that he paid. Confirmed, with no committee'),('35',B,'collect','Withdraws 600 USDT'),('36',A,'repay','Pays 612 USDT: 600 plus the 2% fee. All locks are released'),('37',B,'collect','Withdraws his 12 USDT reward')])+'''
<p class="caption">Aave’s USDT market on Sepolia is over its supply cap. The society treats a refused deposit as no change.</p>
''','This is the ordinary case. Carol’s pledge lets Alice ask for more than her own deposit. Bob pays, Alice acknowledges, Bob is credited, Alice repays with the fee, and Bob collects his reward. Nobody had to vote.')

slide('disputed','','''
<h2 class="title">A disputed payment: 38 to 46</h2>
'''+tx([('38',B,'request','Request 2: 100 USDT. The test script then stopped on a stale read'),('39',B,'cancel','Cancels request 2, by hand, so the run could resume'),('40',B,'request','Request 3: 100 USDT'),('41',C,'claim','Volunteers to pay'),('42',C,'submitReceipt','Files her receipt. Bob says nothing'),('43',A,'propose','Opens a decision: confirm the payment on request 3'),('44',C,'submitLetters','Relays Alice’s letter in favour'),('45',C,'submitLetters','Relays her own letter: two of three members. Carol is credited 100'),('46',B,'repay','Pays 102 USDT')])+'''
<p class="caption">The payer’s own letter counted towards the majority. Here that was Carol’s.</p>
''','Now the requester stays silent, so the society has to decide. Alice opens a decision to confirm, and two letters in favour, from Alice and Carol, are a majority of the three members. Note that Carol voted on her own payment. Transactions 38 and 39 are an accident of the test run, kept here because they are on the chain.')

slide('veto','','''
<h2 class="title">A rejection, vetoed: 47 to 53</h2>
'''+tx([('47',A,'request','Request 4: 50 USDT'),('48',B,'claim','Volunteers to pay'),('49',B,'submitReceipt','Files his receipt'),('50',A,'propose','Opens a decision: reject Bob’s payment'),('51',A,'submitLetters','Relays her own letter in favour of rejecting'),('52',A,'submitLetters','Relays Bob’s veto letter'),('53',A,'submitLetters','Relays Carol’s veto letter. Two vetoes: the decision is vetoed')])+'''
<p class="caption">Two vetoes meet the threshold: a fifth of the members, and never fewer than two.</p>
''','Here Alice denies that Bob paid and moves to reject his receipt, which would cost him a penalty. Bob and Carol each sign a veto letter. Two vetoes are enough, and the decision is closed as vetoed.')

slide('confirm','','''
<h2 class="title">The members confirm instead: 54 to 59</h2>
'''+tx([('54',A,'propose','Opens a new decision: confirm the payment on request 4'),('55',C,'submitLetters','Relays Bob’s letter in favour'),('56',C,'submitLetters','Relays her own letter: a majority. Bob is credited 50'),('57',A,'repay','Pays 51 USDT'),('58',B,'collect','Withdraws 51 USDT'),('59',C,'collect','Withdraws 102 USDT, from request 3')])+'''
<p class="caption">A vetoed decision stays closed. Confirming the payment took a new decision and a member majority.</p>
''','A veto only blocks. To settle the request the members pass a fresh decision confirming the payment, by majority. Alice then repays, and Bob and Carol collect what they are owed. That is the last transaction.')

slide('outcome','','''
<h2 class="title">Where it ended</h2>
'''+tbl(['Member','Collateral','Wallet','Bills paid for them','Bills they paid','Fees paid','Rewards earned'],[13,13,12,18,16,12,16],[
(A,'500','837','650','0','13','0'),(B,'500','2,061','100','650','2','13'),(C,'500','1,602','0','100','0','2')],'tx sum')+'''
<ul class="pts top">
<li>Each member began with 2,000 test USDT and deposited 500.</li>
<li>The society holds 1,500 USDT idle, none on Aave, and a reserve of zero.</li>
<li>Requests 1, 3 and 4 are repaid. Request 2 is cancelled.</li>
</ul>
<p class="caption">All figures are in USDT. Fees and rewards are both 2%, so the reserve gained nothing.</p>
''','The books balance. Alice had 650 of bills paid and paid 13 in fees. Bob paid 650 of bills and earned 13, and paid 2 on his own request. Carol paid 100 and earned 2. Because the fee and the reward are both two percent, the society itself kept nothing.')

slide('limits','','''
<h2 class="title">What is not real yet</h2>
'''+cards([('PLACEHOLDERS','The request, receipt and passport letters were hashes of test phrases. No passport was checked.'),('AAVE','Nothing was supplied on Sepolia. The Aave path is proven on a fork with the cap lifted.'),('THE SAFE','The admin Safe has one owner. It needs real signers before anything else.'),('SMALL SOCIETIES','One member of one is a majority. The founders rule until the society grows.'),('ASSIGNMENT','The random pick of a payer can be influenced by a block proposer.'),('AUDIT','None. The code is experimental and stays on a testnet.')],'cards six')+'''
''','Six honest limits. The vote letters in this run are real and verifiable; the other letters are placeholders. Aave could not be exercised on the live testnet. And the governance is only as strong as the number of members and signers behind it.')

slide('close','cover','''
<p class="kicker">EVERY VOTE IN THIS RUN IS A LETTER YOU CAN OPEN</p>
<h1 class="display">Read the letters</h1>
<p class="lede center">github.com/gearcat0/suiiuris · souspli.org</p>
<p class="meta">The twelve vote letters are in the repository’s letters folder.</p>
''','The contracts, the design document and the twelve vote letters from this run are in the repository. Each letter opens in Souspli and verifies there, with the same signature the chain accepted.')

css='''body { font-family: 'Figtree', Arial, sans-serif; color: #201e1d; }
section { padding: 128px; background: #f5ead8; color: #201e1d; display: flex; flex-direction: column; }
.title { font-family: 'Caprasimo', Georgia, serif; font-weight: 400; font-size: 64px; line-height: 1.14; margin: 0 0 44px; color: #201e1d; }
.display { font-family: 'Caprasimo', Georgia, serif; font-weight: 400; font-size: 120px; line-height: 1.05; margin: 0; }
.lede { font-size: 40px; line-height: 1.35; margin: 0; }
.center { text-align: center; width: 1200px; }
.kicker { font-size: 24px; font-weight: 600; letter-spacing: 1.5px; color: #8c491a; margin: 0 0 12px; }
.meta { font-size: 24px; color: #6b6259; margin: 0; }
.caption { margin-top: auto; font-size: 24px; line-height: 1.4; color: #8c491a; }
.cover { background: #ebddc5; justify-content: center; align-items: center; text-align: center; gap: 36px; }
.divider { background: #3d472b; color: #f5ead8; justify-content: center; align-items: center; text-align: center; gap: 30px; }
.divider .title { color: #f5ead8; margin: 0; }
.divider .lede { color: #dfe5cf; }
.moon { position: absolute; left: 1192px; top: 352px; width: 600px; height: 600px; background: #56633f; }
.cards { display: grid; grid-template-columns: 1fr 1fr 1fr; gap: 32px; }
.six { gap: 28px; }
.card { background: #ebddc5; border-radius: 16px; padding: 32px; }
.ctxt { font-size: 30px; line-height: 1.38; margin: 0; }
.gap { margin-top: 20px; }
.num { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1; color: #c67139; margin: 0 0 16px; }
.sh { font-size: 30px; font-weight: 600; line-height: 1.25; margin: 0 0 10px; }
.two { display: grid; grid-template-columns: 1fr 1fr; gap: 64px; align-items: start; }
.pts { font-size: 30px; line-height: 1.4; margin: 0; padding-left: 36px; }
.pts li { margin-bottom: 18px; }
.top { margin-top: 44px; }
.flow { display: grid; grid-template-columns: 1fr 1fr 1fr 1fr 1fr; gap: 24px; }
.step { background: #ebddc5; border-radius: 16px; padding: 28px; }
.stxt { font-size: 24px; line-height: 1.4; margin: 0; }
.tx { width: 100%; font-size: 24px; color: #201e1d; }
.tx th { color: #8c491a; font-weight: 600; text-align: left; }
.sum { font-size: 30px; }
.alice { color: #8c491a; font-weight: 600; }
.bob { color: #2c5a85; font-weight: 600; }
.carol { color: #4d5a36; font-weight: 600; }
.letter { background: #3d472b; border-radius: 16px; padding: 36px 40px; }
.lkick { font-size: 24px; font-weight: 600; letter-spacing: 1.5px; color: #dfe5cf; margin: 0 0 8px; }
.lword { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1.1; color: #f6a06b; margin: 0 0 20px; }
.lrow { font-size: 24px; line-height: 1.5; color: #f5ead8; margin: 0; }
.lsig { font-size: 24px; color: #dfe5cf; margin: 20px 0 0; }
.bands { display: grid; grid-template-columns: 1fr 1fr; gap: 0; border-radius: 16px; overflow: hidden; }
.band { padding: 32px 40px; }
.idle { background: #ebddc5; }
.aave { background: #3d472b; }
.bnum { font-family: 'Caprasimo', Georgia, serif; font-size: 64px; line-height: 1.1; margin: 0 0 6px; color: #c67139; }
.aave .bnum { color: #f6a06b; }
.btxt { font-size: 30px; margin: 0; }
.lite { color: #f5ead8; }
.chain { display: flex; flex-direction: row; align-items: center; gap: 28px; }
.link { flex: 1; }
.arr { width: 72px; height: 40px; background: #c67139; }
'''

# letter cards under the transaction tables
LC={'admit-alice':[('for','Alice',12,'Admit Alice'),('for','Bob',13,'Admit Alice')],
'admit-others':[('for','Alice',19,'Admit Bob'),('for','Alice',24,'Admit Carol'),('for','Bob',25,'Admit Carol')],
'disputed':[('for','Alice',44,'Confirm the payment on request 3'),('for','Carol',45,'Confirm the payment on request 3')],
'veto':[('for','Alice',51,'Reject payment 4'),('veto','Bob',52,'Reject payment 4'),('veto','Carol',53,'Reject payment 4')],
'confirm':[('for','Bob',55,'Confirm the payment on request 4'),('for','Carol',56,'Confirm the payment on request 4')]}
for sid,ls in LC.items():
    h='<div class="lcs">'+''.join(f'<div class="lc {st}"><p class="lcw">{"In favour" if st=="for" else "Veto"}</p><div class="lct"><p class="lc1">No. {n} · {who}’s letter</p><p class="lc2">{about}</p></div></div>' for st,who,n,about in ls)+'</div>'
    a='<p class="caption">';assert S[sid].count(a)==1;S[sid]=S[sid].replace(a,h+'\n'+a)
css+='''.lcs { display: flex; flex-direction: row; gap: 24px; margin-top: 24px; }
.lc { flex: 1; display: flex; flex-direction: row; align-items: center; gap: 28px; border-radius: 16px; padding: 18px 28px; background: #3d472b; }
.lc.veto { background: #643312; }
.lcw { font-family: 'Caprasimo', Georgia, serif; font-size: 40px; line-height: 1.1; color: #f6a06b; margin: 0; white-space: nowrap; }
.lc1 { font-size: 24px; line-height: 1.4; color: #f5ead8; margin: 0; }
.lc2 { font-size: 24px; line-height: 1.4; color: #dfe5cf; margin: 0; }
'''
deck={"v":5,"createdOnFiles":{"v":1,"at":"2026-12-12T10:23:40Z"},"lists":"css","format":{"v":1,"shared":["project/deck.css"]},
"title":"Suiiuris: a friendly society on chain","order":order,"cover":"cover",
"sections":{"idea":{"description":"What a friendly society is and the one kind of trouble this one is for.","start":"cover"},
"protocol":{"description":"Collateral, the life of a request, deciding by letter, admission and the treasury.","start":"protocol"},
"contracts":{"description":"The contracts and who can change them.","start":"contracts"},
"sepolia":{"description":"Every transaction of the Sepolia test run, in order, and where it ended.","start":"sepolia"}},
"faces":{"caprasimo":{"family":"Caprasimo","href":"https://fonts.googleapis.com/css2?family=Caprasimo&display=swap"},
"figtree":{"family":"Figtree","href":"https://fonts.googleapis.com/css2?family=Figtree:wght@400..700&display=swap"}},"designSystems":[]}
json.dump(deck,open(R+'/deck.json','w'),indent=1,ensure_ascii=False)
open(R+'/deck.css','w').write(css)
for k,v in S.items():open(f'{R}/slides/{k}.html','w').write(v)
print(len(order),order)
