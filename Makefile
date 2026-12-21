.PHONY: release release-build lint test test-history clean bench bench-load bench-fiber properties mutate

release:
	ruby usr/bin/release.rb

release-build:
	ruby usr/bin/release.rb --build-only

lint:
	bundle exec rubocop
	bundle exec rbs validate

test: lint test-history
	POLYRUN_MERGE_FORMATS=json,lcov,cobertura,console bundle exec polyrun parallel-rspec --workers 5 --merge-failures

test-history: properties mutate

properties:
	./bin/polyrun --suite history validate
	./bin/polyrun --suite history property run --id audit_replay --seed 1729 --shrink
	./bin/polyrun --suite history property run --id revision_branch --seed 1729

mutate:
	@mkdir -p tmp
	@./bin/polyrun --suite history mutate --workers 2 --output tmp/history-mutation.json > tmp/history-mutation.stdout; \
	status=$$?; \
	if [ $$status -ne 0 ]; then cat tmp/history-mutation.stdout; exit $$status; fi; \
	ruby -rjson -e 'report = JSON.parse(File.read("tmp/history-mutation.json")); abort "history mutate: incomplete report" unless report["ok"]; puts "history mutate: #{report.fetch("killed")} killed, #{report.fetch("survived")} survived"'

clean:
	rm -rf coverage .pray/cache tmp
	rm -f spec/examples.txt *.gem

bench: bench-load bench-fiber

bench-load:
	env -u BUNDLE_PATH bundle exec ruby benchmarks/load.rb

bench-fiber:
	env -u BUNDLE_PATH SCENARIO=fiber bundle exec ruby benchmarks/load.rb
