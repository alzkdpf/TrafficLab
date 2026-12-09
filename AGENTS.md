# TrafficLab development checks

After implementing a feature or fixing a bug, run `python3 scripts/evaluate.py`. Report the score, skipped checks, and any behavior that still requires manual verification. For UI changes, verify the affected workflow in the app when a macOS GUI is available.

When a check fails twice consecutively, keep its entry in the local evaluation history and use the printed reproduction command. Assign the diagnosis and fix to the highest-capability model available through the authorized workflow. If model selection is unavailable, report that the case is ready for escalation. Re-run the full evaluation after fixing it. Keep evaluation output, captured traffic, and machine-specific data out of commits.
