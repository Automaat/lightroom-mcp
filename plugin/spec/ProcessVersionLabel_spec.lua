local ProcessVersionLabel = require 'ProcessVersionLabel'

describe("process version display labels", function()
    it("canonicalizes English and Chinese labels for all known versions", function()
        for version = 1, 6 do
            local expected = "Version " .. version
            assert.are.equal(expected, ProcessVersionLabel.canonical(expected))
            assert.are.equal(expected, ProcessVersionLabel.canonical("版本 " .. version))
            assert.are.equal(expected, ProcessVersionLabel.canonical("版本" .. version))
        end
    end)

    it("does not guess unknown values", function()
        for _, value in ipairs({ "Version 7", "版本 7", "unexpected 6", 6, false }) do
            assert.is_nil(ProcessVersionLabel.canonical(value))
        end
        assert.is_nil(ProcessVersionLabel.canonical(nil))
    end)
end)
