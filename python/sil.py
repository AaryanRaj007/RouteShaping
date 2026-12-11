"""Self-imitation (Oh et al. 2018, "Self-Imitation Learning") for mountain_v6.

Keeps the fastest summit episodes the trucks drove (raw observations, the actions taken,
the rewards PPO saw), and between PPO updates pushes the policy toward those actions where
the episode did better than the value net expects:
    loss = -log pi(a|s) * max(R - V(s), 0) + 0.5 * VALUE_W * max(R - V(s), 0)^2
States where the policy already does as well (R <= V) give no push, so it only copies
what beat its own expectation. Off unless train.py gets --sil <weight>.

    python/.venv/bin/python python/sil.py      # self-check
"""
import numpy as np
import torch

KEEP = 40          # episodes kept (fastest by lap time)
BATCHES = 4        # updates per PPO rollout
BATCH = 512
VALUE_W = 0.01     # the paper's value weight
GRAD_CLIP = 0.5


class SelfImitation:
    def __init__(self, n_envs, gamma, weight, keep=KEEP):
        self.gamma, self.weight, self.keep = gamma, weight, keep
        self.open = [[] for _ in range(n_envs)]  # per truck: [(raw obs, action, reward)]
        self.kept = []                            # [(lap time, obs, actions, returns)], fastest first
        self.last = {}                            # stats of the last update, for status

    def step(self, raw_obs, actions, rewards, dones, infos):
        """One env step: raw_obs is what each truck saw before acting."""
        for i, info in enumerate(infos):
            self.open[i].append((raw_obs[i], actions[i], float(rewards[i])))
            if dones[i]:
                ep, self.open[i] = self.open[i], []
                # a crest variant's start (moved, other speed) has no fair full-lap time: not ranked
                if info.get("end") == "summit" and "summit_time" in info and not info.get("varied"):
                    self.add(info["summit_time"], ep)

    def add(self, lap_time, ep):
        if len(self.kept) >= self.keep and lap_time >= self.kept[-1][0]:
            return
        r = np.array([e[2] for e in ep], np.float32)
        ret = np.zeros_like(r)
        acc = 0.0
        for k in range(len(r) - 1, -1, -1):  # a summit ends the episode: nothing after it
            acc = r[k] + self.gamma * acc
            ret[k] = acc
        self.kept.append((lap_time, np.stack([e[0] for e in ep]).astype(np.float32),
                          np.stack([e[1] for e in ep]).astype(np.float32), ret))
        self.kept.sort(key=lambda e: e[0])
        del self.kept[self.keep:]

    def update(self, policy, normalize):
        """BATCHES gradient steps on kept transitions; normalize maps raw obs dicts to the policy's input."""
        if not self.kept or self.weight <= 0:
            return
        obs = np.concatenate([e[1] for e in self.kept])
        act = np.concatenate([e[2] for e in self.kept])
        ret = np.concatenate([e[3] for e in self.kept])
        rng = np.random.default_rng()
        used, losses = [], []
        for _ in range(BATCHES):
            idx = rng.integers(0, len(ret), min(BATCH, len(ret)))
            o = torch.as_tensor(normalize({"obs": obs[idx]})["obs"])
            values, logp, _ = policy.evaluate_actions({"obs": o}, torch.as_tensor(act[idx]))
            adv = (torch.as_tensor(ret[idx]) - values.flatten()).clamp(min=0.0)
            loss = self.weight * (-(logp * adv.detach()).mean() + 0.5 * VALUE_W * (adv ** 2).mean())
            policy.optimizer.zero_grad()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(policy.parameters(), GRAD_CLIP)
            policy.optimizer.step()
            used.append(float((adv > 0).float().mean()))
            losses.append(loss.item())
        self.last = {"episodes": len(self.kept), "transitions": int(len(ret)),
                     "lap_times": [round(self.kept[0][0], 2), round(self.kept[-1][0], 2)],
                     "share_better": round(float(np.mean(used)), 3), "loss": round(float(np.mean(losses)), 4)}


if __name__ == "__main__":  # self-check: returns, keep-the-fastest, and an update raises log pi of a good action
    import gymnasium as gym
    from stable_baselines3 import PPO
    from stable_baselines3.common.vec_env import DummyVecEnv

    class E(gym.Env):
        observation_space = gym.spaces.Dict({"obs": gym.spaces.Box(-1, 1, (3,), np.float32)})
        action_space = gym.spaces.Box(-1, 1, (2,), np.float32)
        def reset(self, seed=None, options=None): return {"obs": np.zeros(3, np.float32)}, {}
        def step(self, a): return {"obs": np.zeros(3, np.float32)}, 0.0, False, False, {}

    s = SelfImitation(1, 0.5, 1.0, keep=2)
    for t, n in [(30.0, 3), (27.0, 2), (28.0, 2), (31.0, 1)]:
        for k in range(n):
            s.step(np.zeros((1, 3)), np.full((1, 2), 0.8), [1.0], [k == n - 1], [{"end": "summit", "summit_time": t}])
    assert [e[0] for e in s.kept] == [27.0, 28.0], s.kept
    assert np.allclose(s.kept[0][3], [1.5, 1.0]), s.kept[0][3]
    model = PPO("MultiInputPolicy", DummyVecEnv([E]), device="cpu")
    o = {"obs": torch.zeros(1, 3)}
    before = model.policy.evaluate_actions(o, torch.full((1, 2), 0.8))[1].item()
    for _ in range(20):
        s.update(model.policy, lambda x: x)
    after = model.policy.evaluate_actions(o, torch.full((1, 2), 0.8))[1].item()
    assert after > before, (before, after)
    print(f"ok: kept {[e[0] for e in s.kept]}, log pi of the imitated action {before:.3f} -> {after:.3f}, {s.last}")
